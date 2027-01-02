import CoreGraphics
import Foundation

/// What the app remembers about menu bar icons across launches, persisted in UserDefaults: the icons seen so far, and the
/// section the user keeps each icon in and the icons to move back (`SectionKeeper`). `NewItemPlacer` (app layer) owns one
/// and decides with it.
@MainActor
public final class ItemMemoryStore {
    private let defaults: UserDefaults

    /// Seen icons: a JSON array of `{bundleID, key}`. The suffixes of these keys are format versions.
    private static let knownKey = "knownItemIdentities.v2"
    /// The remembered section of each icon (`SectionKeeper.encode`).
    private static let sectionsKey = "itemSections.v2"
    /// Icons moved out temporarily that must go back (`PendingReturn.encode`): written before the move out, removed once
    /// the icon is back.
    private static let pendingReturnsKey = "pendingItemReturns.v1"
    /// The seen set covers every icon present when new-icon placement started (`seedArrangedBaseline`): without this
    /// every icon the user never arranged would count as a new app's.
    private static let arrangedBaselineKey = "arrangedNewItemsBaseline.v1"

    /// Icons seen so far; nil means the first scan hasn't happened yet (`seedArrangedBaseline`).
    public private(set) var known: Set<ItemIdentity>?
    /// The remembered sections.
    public private(set) var keeper: SectionKeeper
    /// Returns recorded during this run (`notePendingReturn`); the ones loaded at launch are in `keeper`. Both are
    /// persisted together.
    private var runPendingReturns: [ItemIdentity: PendingReturn] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        known = defaults.data(forKey: Self.knownKey)
            .flatMap { try? JSONDecoder().decode([ItemIdentity].self, from: $0) }.map { Set($0) }
        var memory: [ItemIdentity: MenuBarSection] = [:]
        do {
            if let data = defaults.data(forKey: Self.sectionsKey) {
                memory = try SectionKeeper.decode(data)
            }
        } catch {
            FrostLog.newItems.error("failed to read the remembered sections: \(error, privacy: .public)")
        }
        let pending = defaults.data(forKey: Self.pendingReturnsKey).flatMap { try? PendingReturn.decode($0) } ?? [:]
        if !pending.isEmpty {
            FrostLog.newItems.notice("\(pending.count) item(s) Menubar Manager moved out temporarily before quitting go back")
        }
        keeper = SectionKeeper(memory: memory, pendingReturns: pending)
    }

    // MARK: - New apps' icons

    /// Completes the seen set with every current icon and every remembered one, once (persisted), so only icons that
    /// appear after this count as new (`isNewOnArrangedBar`). Moves nothing. Returns whether it seeded.
    @discardableResult
    public func seedArrangedBaseline(_ items: [MenuBarItem]) -> Bool {
        guard !defaults.bool(forKey: Self.arrangedBaselineKey) else { return false }
        remember(Set(items.compactMap(\.identity)).union(keeper.memory.keys), seeding: true)
        defaults.set(true, forKey: Self.arrangedBaselineKey)
        FrostLog.newItems.notice("""
            new icons are placed from now on: \(self.known?.count ?? 0, privacy: .public) icon(s) count as seen
            """)
        return true
    }

    /// Whether `item` is a new app's icon: the seen set has been completed (`seedArrangedBaseline`), its
    /// identity is resolved and unique among `items`, it was never seen and never arranged.
    public func isNewOnArrangedBar(_ item: MenuBarItem, among items: [MenuBarItem]) -> Bool {
        guard defaults.bool(forKey: Self.arrangedBaselineKey), let known, let identity = item.identity else { return false }
        return keeper.memory[identity] == nil && !known.contains(identity)
            && items.filter { $0.identity == identity }.count == 1
    }

    /// Records a new icon's section and marks it as seen. Returns false (nothing recorded) when its identity is
    /// unresolved or shared with another of `items`.
    @discardableResult
    public func recordArranged(_ item: MenuBarItem, in section: MenuBarSection, among items: [MenuBarItem]) -> Bool {
        guard let identity = item.identity, record(item, in: section, among: items) else { return false }
        remember([identity], seeding: false)
        return true
    }

    // MARK: - Recording

    /// Marks icons as seen (`seeding`: the first decision, which records the seen set even when it is empty).
    public func remember(_ identities: Set<ItemIdentity>, seeding: Bool) {
        guard seeding || !identities.isEmpty else { return }
        let updated = (known ?? []).union(identities)
        guard updated != known else { return }
        known = updated
        saveKnown(updated)
    }

    /// Records that `item` now belongs to `section` (`SectionKeeper.record`) and saves it. Returns false (nothing
    /// recorded) when its identity is unresolved or shared by several of `items`.
    @discardableResult
    public func record(_ item: MenuBarItem, in section: MenuBarSection, among items: [MenuBarItem]) -> Bool {
        guard keeper.record(item, in: section, among: items) else { return false }
        saveSections()
        return true
    }

    /// Frost is about to move `item` out of its slot in `layout` (trusted, collapsed) temporarily: records that it must go
    /// back there, so that if Frost quits before it can, the next launch moves it back into that slot
    /// (`SectionKeeper.pendingReturns`, `PendingReturn`). Returns the identity recorded (nil: unresolved, shared with
    /// another of `items` or not in `layout`; nothing recorded).
    public func notePendingReturn(of item: MenuBarItem, in layout: MenuBarLayout,
                                  among items: [MenuBarItem]) -> ItemIdentity? {
        guard let identity = item.identity, items.filter({ $0.identity == identity }).count <= 1,
              let slot = PendingReturn.make(for: item, in: layout) else { return nil }
        runPendingReturns[identity] = slot
        savePendingReturns()
        return identity
    }

    /// The icon was seen back in its slot, or is gone.
    public func completeVerifiedReturn(_ identity: ItemIdentity) {
        let current = runPendingReturns.removeValue(forKey: identity) != nil
        let loaded = keeper.returnCompleted(identity)
        if current || loaded { savePendingReturns() }
    }

    // MARK: - Saving

    private func savePendingReturns() {
        let all = keeper.pendingReturns.merging(runPendingReturns) { _, run in run }
        guard !all.isEmpty else {
            defaults.removeObject(forKey: Self.pendingReturnsKey)
            return
        }
        do {
            defaults.set(try PendingReturn.encode(all), forKey: Self.pendingReturnsKey)
        } catch {
            FrostLog.newItems.error("failed to save the items to move back: \(error, privacy: .public)")
        }
    }

    private func saveKnown(_ identities: Set<ItemIdentity>) {
        do {
            let sorted = identities.sorted { ($0.bundleID, $0.key) < ($1.bundleID, $1.key) }
            defaults.set(try JSONEncoder().encode(sorted), forKey: Self.knownKey)
        } catch {
            FrostLog.newItems.error("failed to save known items: \(error, privacy: .public)")
        }
    }

    private func saveSections() {
        do {
            defaults.set(try SectionKeeper.encode(keeper.memory), forKey: Self.sectionsKey)
        } catch {
            FrostLog.newItems.error("failed to save the remembered sections: \(error, privacy: .public)")
        }
    }
}
