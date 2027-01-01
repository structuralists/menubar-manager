import AppKit

/// Which entry of the order table belongs to which icon.
///
/// Accessibility doesn't give the name an entry has, and an app can have entries left over from icons it no longer
/// shows, or an icon without an entry yet. Some seconds after an icon appears, macOS writes every drawn icon's place
/// into the table. An icon's own entry is then the one that lies where the icon is, so the two can be paired without
/// moving anything. A pair stays true for as long as the app keeps its icon, so it is remembered.
@MainActor
public final class OrderTableNames {
    public static let shared = OrderTableNames(defaults: .standard)

    private static let storageKey = "orderTableEntries.v1"
    private let defaults: UserDefaults
    /// Icon identity -> entry. An icon with a shared identity is never recorded.
    private var entries: [String: String]

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        entries = defaults.dictionary(forKey: Self.storageKey) as? [String: String] ?? [:]
    }

    private static func storageName(_ identity: ItemIdentity) -> String { "\(identity.bundleID)\u{1}\(identity.key)" }

    /// The entry of `item`, or nil when it isn't known.
    public func entry(of item: MenuBarItem, among items: [MenuBarItem], in table: [String: Double]) -> String? {
        guard let identity = item.identity, let pid = item.pid,
              items.filter({ $0.identity == identity }).count == 1 else { return nil }
        if let known = entries[Self.storageName(identity)], table[known] != nil { return known }
        // One icon and one entry need no proof: a wrong guess moves nothing, and is put back.
        let own = MenuBarOrderTable.entries(ofProcess: pid, in: table)
        return own.count == 1 && items.filter({ $0.pid == pid }).count == 1 ? own.first?.key : nil
    }

    /// What the table says about where each known icon is, for telling icons without names apart. `own` are Frost's
    /// own icons.
    public func keys(own: [AXMenuBarInventory.OwnItem], table: [String: Double]) -> OrderTableKeys {
        var numbers: [String: [String: Double]] = [:]
        for (name, entry) in entries {
            guard let number = table[entry], let separator = name.firstIndex(of: "\u{1}") else { continue }
            numbers[String(name[..<separator]), default: [:]][String(name[name.index(after: separator)...])] = number
        }
        return OrderTableKeys(numbers: numbers, own: own.compactMap { item in
            MenuBarOrderTable.ownKey(autosaveName: item.autosaveName, in: table).flatMap { table[$0] }
                // The right edge: a divider that hides icons is as wide as all of them.
                .map { OrderTableKeys.Place(x: item.frame.maxX, number: $0) }
        })
    }

    private func isUnclear(_ identity: ItemIdentity) -> Bool {
        entries[Self.storageName(identity)].map(doubtful.contains) ?? true
    }

    /// Pairs icons with entries when the table was just written by macOS. Call it after every read of the bar.
    public func learn(from items: [MenuBarItem], table: [String: Double]) {
        for (pid, drawn) in Dictionary(grouping: items.filter { $0.frame.width > 0 }, by: \.pid) {
            guard let pid, drawn.contains(where: { $0.identity.map { isUnclear($0) } ?? false })
            else { continue }
            let own = MenuBarOrderTable.entries(ofProcess: pid, in: table)
            for (id, entry) in Self.match(drawn, entries: own, among: items, table: table) {
                guard let identity = drawn.first(where: { $0.windowID == id })?.identity,
                      drawn.filter({ $0.identity == identity }).count == 1 else { continue }
                entries[Self.storageName(identity)] = entry
                doubtful.remove(entry)
                FrostLog.mover.notice("order table: \(entry, privacy: .public) belongs to item \(id, privacy: .public)")
            }
        }
        if entries != defaults.dictionary(forKey: Self.storageKey) as? [String: String] {
            defaults.set(entries, forKey: Self.storageKey)
        }
    }

    /// Entries that didn't move their icon although macOS applies the table: paired again when it next can be.
    private var doubtful: Set<String> = []

    /// The pairs known so far, for noticing a new one.
    public var known: [String: String] { entries }

    /// An entry didn't move its icon, and nothing else either. It is kept until the icon's place shows another one.
    func doubt(_ entry: String) { doubtful.insert(entry) }

    /// An entry turned out to belong to something else: another icon moved.
    func forget(_ entry: String) {
        entries = entries.filter { $0.value != entry }
        defaults.set(entries, forKey: Self.storageKey)
    }

    /// The pairs that are certain: every icon of the app has exactly one entry at its place, and no two share one.
    /// Otherwise none, since one doubtful pair makes the others doubtful.
    static func match(_ drawn: [MenuBarItem], entries: [String: Double], among items: [MenuBarItem],
                      table: [String: Double]) -> [CGWindowID: String] {
        // macOS writes whole numbers and Frost never does (`MenuBarOrderTable.place`), so a fraction means the numbers
        // are older than the last move.
        guard let origin = items.first(where: { $0.axIdentifier == controlCenterIdentifier }) ?? controlCenter(in: items),
              let originEntry = table[MenuBarOrderTable.controlCenterKey],
              entries.values.allSatisfy({ $0 == $0.rounded() }) else { return [:] }
        let candidates = drawn.map { item in
            let place = originEntry + origin.frame.maxX - item.frame.maxX
            return (id: item.windowID, entries: entries.mapValues { place - $0 }.filter { offset.contains($0.value) })
        }
        // A leftover entry can lie near an icon by chance. The app's other icons then tell which one is right, since
        // all of them are the same distance from their entries.
        let certain = candidates.filter { $0.entries.count == 1 }.compactMap { $0.entries.values.first }.sorted()
        let usual = certain.isEmpty ? nil : certain[certain.count / 2]
        var pairs: [CGWindowID: String] = [:]
        for candidate in candidates {
            var here = candidate.entries
            if here.count > 1, let usual { here = here.filter { abs($0.value - usual) <= 3 } }
            guard here.count == 1, let entry = here.first?.key, !pairs.values.contains(entry) else { return [:] }
            pairs[candidate.id] = entry
        }
        return pairs
    }

    private static let controlCenterIdentifier = "com.apple.menuextra.controlcenter"

    /// The second item from the right edge: macOS keeps the clock and Control Center there.
    private static func controlCenter(in items: [MenuBarItem]) -> MenuBarItem? {
        let trailing = items.sorted { $0.frame.maxX > $1.frame.maxX }.prefix(2)
        guard trailing.count == 2, let item = trailing.last, item.bundleID == SystemItemRules.menuBarAgentBundleID
        else { return nil }
        return item
    }

    /// How far an icon's place and its entry lie apart when they belong together: 7 or 15 points were measured on
    /// 27.2. The range is narrower than the narrowest icon, so it never covers two neighbours.
    static let offset: ClosedRange<Double> = -2...24
}
