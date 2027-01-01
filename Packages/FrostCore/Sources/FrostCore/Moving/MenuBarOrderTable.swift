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
        guard let table = read(), let placed = placing(item, side, of: target, in: table) else { return false }
        return write(placed)
    }

    /// Gives `item` its earlier number back.
    static func restore(_ item: String, to position: Double?) {
        guard var table = read() else { return }
        table[item] = position
        _ = write(table)
    }

    private static func write(_ table: [String: Double]) -> Bool {
        CFPreferencesSetAppValue(key, table as CFDictionary, domain)
        return CFPreferencesAppSynchronize(domain)
    }

    /// `table` with `item` beside `target`. Each move between the same two entries halves their distance, so when it
    /// gets small all entries are first spread out again in the same order.
    static func placing(_ item: String, _ side: Side, of target: String, in table: [String: Double])
        -> [String: Double]? {
        var table = table
        guard var position = position(side, of: target, moving: item, in: table) else { return nil }
        if abs(position - (table[target] ?? position)) < smallestStep {
            let order = table.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
            for (index, entry) in order.enumerated() { table[entry.key] = Double(index) * 32 + 0.5 }
            guard let spread = self.position(side, of: target, moving: item, in: table) else { return nil }
            position = spread
        }
        // Never a whole number: that is how a number macOS wrote is told from one of ours (`OrderTableNames`).
        table[item] = position == position.rounded() ? position + smallestStep / 2 : position
        return table
    }

    static let smallestStep = 0.01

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

    /// All entries of one app, leftover ones included.
    static func entries(ofProcess pid: pid_t, in table: [String: Double]) -> [String: Double] {
        for name in ownerNames(pid: pid) {
            let entries = table.filter { $0.key.hasPrefix("status:\(name)::") }
            if !entries.isEmpty { return entries }
        }
        return [:]
    }

    private static func ownerNames(pid: pid_t) -> [String] {
        let app = NSRunningApplication(processIdentifier: pid)
        return [app?.bundleIdentifier, app?.executableURL?.lastPathComponent, app?.localizedName].compactMap { $0 }
    }
}
