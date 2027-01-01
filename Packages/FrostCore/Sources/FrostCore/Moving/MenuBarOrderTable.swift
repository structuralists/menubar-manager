import AppKit

/// The order macOS 27 keeps for the trailing area of the menu bar: one number per status item, larger further left.
/// `MenuBarAgent` lays the bar out again when a number changes, so an item can be moved without a ⌘-drag.
///
/// Prototype. The table is private to the system and not documented.
public enum MenuBarOrderTable {
    public enum Side: Sendable { case left, right }

    static var key: CFString { "TrailingItemPreferredPositions" as CFString }
    static let controlCenterKey = "module:BentoBox-0"
    static var domain: CFString {
        (NSHomeDirectory() + "/Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar") as CFString
    }

    public static func read() -> [String: Double]? {
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue(key, domain) as? [String: NSNumber])?.mapValues(\.doubleValue)
    }

    /// Puts `item` directly beside `target`; false when the table can't be read or written.
    public static func place(_ item: String, _ side: Side, of target: String) -> Bool {
        guard var table = read(), let position = position(side, of: target, moving: item, in: table) else { return false }
        table[item] = position
        CFPreferencesSetAppValue(key, table as CFDictionary, domain)
        return CFPreferencesAppSynchronize(domain)
    }

    /// Halfway between the target and the entry next to it on that side.
    static func position(_ side: Side, of target: String, moving item: String, in table: [String: Double]) -> Double? {
        guard item != target, let at = table[target] else { return nil }
        let others = table.filter { $0.key != item && $0.key != target }.values
        switch side {
        case .left: return others.filter { $0 > at }.min().map { (at + $0) / 2 } ?? at + 30
        case .right: return others.filter { $0 < at }.max().map { (at + $0) / 2 } ?? at - 30
        }
    }

    /// The entry of one of this app's own items.
    public static func ownKey(autosaveName: String, in table: [String: Double]) -> String? {
        ownerNames(pid: getpid()).map { "status:\($0)::\(autosaveName)" }.first { table[$0] != nil }
    }

    /// The entry of another app's item. Accessibility does not give the name the table uses, so an app's items are
    /// matched to its entries by order, and only when there are equally many of both.
    public static func key(of item: MenuBarItem, among items: [MenuBarItem], in table: [String: Double]) -> String? {
        guard let pid = item.pid else { return nil }
        let drawn = items.filter { $0.pid == pid && $0.frame.width > 0 }.sorted { $0.frame.minX > $1.frame.minX }
        guard let index = drawn.firstIndex(where: { $0.windowID == item.windowID }) else { return nil }
        for name in ownerNames(pid: pid) {
            let entries = table.filter { $0.key.hasPrefix("status:\(name)::") }.sorted { $0.value < $1.value }
            if !entries.isEmpty { return entries.count == drawn.count ? entries[index].key : nil }
        }
        return nil
    }

    private static func ownerNames(pid: pid_t) -> [String] {
        let app = NSRunningApplication(processIdentifier: pid)
        return [app?.bundleIdentifier, app?.executableURL?.lastPathComponent, app?.localizedName].compactMap { $0 }
    }
}
