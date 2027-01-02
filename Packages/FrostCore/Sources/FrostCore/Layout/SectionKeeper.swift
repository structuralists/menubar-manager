import CoreGraphics
import Foundation

/// The section the user keeps each icon in, and the icons that still have to go back to their section.
///
/// An app whose status item has no stable autosave name (or whose saved position is lost) gets its icon re-added at the
/// far left of all status items when it relaunches. `ArrangedSectionKeeper` decides which icons to move back from this.
public struct SectionKeeper: Equatable, Sendable {
    /// identity → the section the user keeps that icon in.
    public private(set) var memory: [ItemIdentity: MenuBarSection]
    /// identity → the slot that icon must go back to: it was moved out temporarily (to open its menu from the bar) and
    /// the app quit before it could move it back. Loaded at launch; an entry is dropped once the icon was seen back in
    /// its slot (`returnCompleted`).
    public private(set) var pendingReturns: [ItemIdentity: PendingReturn]

    public init(memory: [ItemIdentity: MenuBarSection] = [:], pendingReturns: [ItemIdentity: PendingReturn] = [:]) {
        self.memory = memory
        self.pendingReturns = pendingReturns
    }

    /// The icon is back in its slot. Returns whether `pendingReturns` changed.
    public mutating func returnCompleted(_ identity: ItemIdentity) -> Bool {
        pendingReturns.removeValue(forKey: identity) != nil
    }

    /// Records that `item` now belongs to `section` (the user dropped it there in the layout editor, or a new icon was
    /// placed there). Returns false (nothing recorded) when its identity is unresolved or shared by several of `items`
    /// (the current menu bar items).
    @discardableResult
    public mutating func record(_ item: MenuBarItem, in section: MenuBarSection, among items: [MenuBarItem]) -> Bool {
        guard let identity = item.identity, items.filter({ $0.identity == identity }).count <= 1 else { return false }
        memory[identity] = section
        return true
    }

    /// Where an icon goes that has no neighbour to go next to: the section's boundary, like the layout editor's drop at
    /// the end of Hidden / Always Hidden (`.leftOf` the section's divider); Visible goes right of the app's icon, where
    /// icons clicked in the bar are moved too.
    public static func destination(for section: MenuBarSection, controls: FrostControlWindows) -> MoveDestination {
        switch section {
        case .alwaysHidden: .leftOf(controls.alwaysHiddenSeparator)
        case .hidden: .leftOf(controls.hiddenSeparator)
        case .visible: .rightOf(controls.icon)
        }
    }

    // MARK: - Persistence

    private struct Entry: Codable {
        var bundleID: String
        var key: String
        var section: MenuBarSection
    }

    /// Persistence format (version 2): a JSON array of `{bundleID, key, section}` sorted by bundleID, then key (stable
    /// contents). The key it is stored under carries the format version.
    public static func encode(_ memory: [ItemIdentity: MenuBarSection]) throws -> Data {
        let entries = memory
            .map { Entry(bundleID: $0.key.bundleID, key: $0.key.key, section: $0.value) }
            .sorted { ($0.bundleID, $0.key) < ($1.bundleID, $1.key) }
        return try JSONEncoder().encode(entries)
    }

    public static func decode(_ data: Data) throws -> [ItemIdentity: MenuBarSection] {
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        return Dictionary(entries.map { (ItemIdentity(bundleID: $0.bundleID, key: $0.key), $0.section) },
                          uniquingKeysWith: { _, last in last })
    }
}
