import CoreGraphics
import Darwin

/// Icons the user arranged into a hidden section that macOS 27 currently doesn't report.
///
/// A hidden icon can be missing from Accessibility altogether, so a list built only from the scan leaves it out. Frost
/// knows it from the arrangement (`ItemMemoryStore`), which is enough to list it and find its saved picture. Only icons
/// of running apps are listed: an app that has quit has no icon.
public struct UnreportedItems: Sendable {
    /// Each icon as the bar last reported it in this run: its size and names.
    private var lastReported: [ItemIdentity: MenuBarItem] = [:]

    /// Icons that stayed missing while every icon was drawn: their app no longer has them.
    private var gone: Set<CGWindowID> = []

    public init() {}

    public mutating func observe(_ items: [MenuBarItem]) {
        for item in items where item.isReported && item.frame.width > 0 {
            if let identity = item.identity { lastReported[identity] = item }
            gone.remove(item.windowID)
        }
    }

    /// - Parameters:
    ///   - sections: the remembered arrangement.
    ///   - items: what the bar reports now.
    ///   - running: the process of each running app, by bundle ID.
    ///   - isEverythingDrawn: nothing is hidden at the moment, so what is missing is gone until it is reported again.
    /// - Returns: the missing icons, in a stable order. Their IDs are the ones a scan would give them, so an icon that
    ///   is reported again keeps its tile and its picture.
    public mutating func items(sections: [ItemIdentity: MenuBarSection], reported items: [MenuBarItem],
                      running: [String: pid_t], isEverythingDrawn: Bool = false) -> [MenuBarItem] {
        let reported = Set(items.compactMap(\.identity))
        let missing = sections.compactMap { identity, section -> MenuBarItem? in
            guard section != .visible, !identity.isLegacy, !reported.contains(identity),
                  let pid = running[identity.bundleID] else { return nil }
            let last = lastReported[identity]
            let id = AXMenuBarInventory.windowID(bundleID: identity.bundleID, identityKey: identity.key, pid: pid)
            return MenuBarItem(windowID: id, frame: last?.frame ?? Self.unknownFrame, isOnScreen: false,
                               windowTitle: last?.windowTitle ?? "", bundleID: identity.bundleID, pid: pid,
                               axDescription: last?.axDescription ?? ItemIdentityKey.text(of: identity.key),
                               axTitle: last?.axTitle, axIdentifier: last?.axIdentifier, identityKey: identity.key,
                               isReported: false)
        }
        if isEverythingDrawn { gone.formUnion(missing.map(\.windowID)) }
        return missing.filter { !gone.contains($0.windowID) }.sorted { ($0.frame.minX, $0.bundleID ?? "", $0.identityKey ?? "")
            < ($1.frame.minX, $1.bundleID ?? "", $1.identityKey ?? "") }
    }

    /// A usual icon's size, for one not reported since Frost started.
    static let unknownFrame = CGRect(x: 0, y: 0, width: 30, height: 24)
}
