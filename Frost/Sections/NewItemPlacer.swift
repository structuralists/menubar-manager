import AppKit
import FrostCore
import Observation

/// Gives the icons the system adds to the menu bar their place. An icon its app re-added elsewhere (a relaunch) goes back
/// into the section the user arranged it in, unless "Keep icons in their sections" is off. A new app's icon is remembered
/// in the band the bar has it in, or moved to Hidden from the Always Hidden band, where the user would not find it. Other
/// icons that were never arranged count as Visible wherever they are (`ArrangedLayout`). The rules are in
/// `ArrangedSectionKeeper`; what is remembered is in `ItemMemoryStore`.
///
/// Where the bar has an icon can only be read while every icon is drawn, so a check reveals the bar once. It waits until
/// that disturbs nobody: not editing, no move, no mouse button held, no menu open, the user present, the Frost Bar closed
/// and not forwarding a click (`isPaused`).
///
/// It also puts back icons that were moved out for a click when the app quit (`recoverInterruptedReturns`).
@MainActor
final class NewItemPlacer {
    private let scanner: MenuBarItemScanner
    private let mover: ItemMover
    private let sections: SectionController
    private let permissions: PermissionsService
    private let preferences: Preferences
    private let presence: UserPresenceMonitor
    private static let debounce: Duration = .milliseconds(500)
    private static let retryDelay: Duration = .seconds(2)
    /// Seen icons, remembered sections and pending returns (persisted).
    private let store: ItemMemoryStore
    /// The items were read again before the seen set was completed (`ItemMemoryStore.seedArrangedBaseline`).
    private var refreshedForSeeding = false
    private var evaluateTask: Task<Void, Never>?
    /// Placement waits while this is true (the Frost Bar is open: moving items would rearrange it under the user's
    /// pointer; or it is forwarding a click, which waits for the mover and would otherwise be starved by the rest of a
    /// batch). Set by the app delegate.
    var isPaused: () -> Bool = { false }

    init(scanner: MenuBarItemScanner, mover: ItemMover, sections: SectionController, permissions: PermissionsService,
         preferences: Preferences, presence: UserPresenceMonitor,
         defaults: UserDefaults = .standard) {
        self.scanner = scanner
        self.mover = mover
        self.sections = sections
        self.permissions = permissions
        self.preferences = preferences
        self.presence = presence
        store = ItemMemoryStore(defaults: defaults)
    }

    func start() {
        observe()
        schedule(after: Self.debounce)
    }

    /// Re-decides (debounced) when the scan results, section state, permissions, presence or the setting change.
    private func observe() {
        withObservationTracking {
            _ = scanner.items
            _ = sections.isEditing
            _ = permissions.canManageItems
            _ = presence.isAway
            _ = preferences.keepItemSections
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.schedule(after: Self.debounce)
                self.observe()
            }
        }
    }

    private func schedule(after delay: Duration) {
        evaluateTask?.cancel()
        evaluateTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.evaluate()
        }
    }

    private func evaluate() async {
        guard permissions.canManageItems else { return }
        if !refreshedForSeeding {
            await scanner.refreshItems()
            refreshedForSeeding = true
        }
        // `observe` re-triggers a decision when any of these change.
        guard scanner.status == .ok, !sections.isEditing, !presence.isAway,
              let controls = sections.controlWindows else { return }
        store.seedArrangedBaseline(scanner.items)
        if !store.keeper.pendingReturns.isEmpty {
            guard !mover.isBusy, !UserMouseButtons.isAnyHeld, !isPaused(), !ItemClicker.isMenuOnScreen() else {
                schedule(after: Self.retryDelay)
                return
            }
            // In a task that doesn't inherit cancellation: the rescans during the moves re-trigger `observe`, which cancels
            // the evaluation task.
            await Task { @MainActor in await self.recoverInterruptedReturns(controls: controls) }.value
        }
        await keepArrangedSections()
    }

    /// `item` is about to be moved out of its slot in `layout` for a click: records that it must go back there, so that if
    /// the app quits before it can, the next launch moves it back into that slot (`SectionKeeper.pendingReturns`). Returns
    /// the identity recorded (nil: unresolved or shared, nothing recorded).
    func notePendingReturn(of item: MenuBarItem, in layout: MenuBarLayout) -> ItemIdentity? {
        store.notePendingReturn(of: item, in: layout, among: scanner.items)
    }

    /// The item recorded by `notePendingReturn` is back (or gone).
    func completeReturn(_ identity: ItemIdentity) { store.completeVerifiedReturn(identity) }

    /// Puts back the icons an earlier run moved out for a click and didn't get to move back.
    private func recoverInterruptedReturns(controls: FrostControlWindows) async {
        do {
            try await mover.transaction {
                await sections.revealingForMove {
                    for (identity, pending) in store.keeper.pendingReturns {
                        await scanner.refreshItems()
                        let matches = scanner.items.filter { $0.identity == identity }
                        guard matches.count == 1, let item = matches.first, item.isMovable else { continue }
                        @MainActor func currentLayout() -> MenuBarLayout {
                            let own = Set(sections.ownItems().map { AXMenuBarInventory.ownWindowID(autosaveName: $0.autosaveName) })
                            return ArrangedLayout.layout(of: scanner.items, own: own,
                                                         remembered: { self.rememberedSection(of: $0) })
                        }
                        let plan = pending.restorePlan(for: item.windowID, in: currentLayout(), controls: controls)
                        do {
                            try await mover.move(item.windowID, to: plan.destination(in: currentLayout()))
                            await scanner.refreshItems()
                            if plan.isInPlace(in: currentLayout()) { completeReturn(identity) }
                        } catch {
                            FrostLog.newItems.error("an icon that must go back stays noted: \(error, privacy: .public)")
                        }
                    }
                }
            }
        } catch {
            FrostLog.newItems.error("moving icons back is put off: \(error, privacy: .public)")
        }
    }

    // MARK: - Keeping relaunched icons in their arranged sections

    /// Icons already checked against their arranged section during this run (`ArrangedSectionKeeper`): each window
    /// once, when it first appears. Never pruned: an icon that disappears and comes back with the same window (an app
    /// hiding and showing it) is not checked again, so it never costs a reveal per blink; a relaunch is a new window.
    private var arrangedChecked: Set<CGWindowID> = []
    /// The icons waiting for a check and since when that set is unchanged: a burst of launches (login) is checked
    /// with one reveal once it has settled (`arrangedSettle`).
    private var arrangedCandidates: Set<CGWindowID> = []
    private var arrangedCandidatesSince: ContinuousClock.Instant = .now
    private static let arrangedSettle: Duration = .milliseconds(1500)
    /// How often each icon's move was put off because its entry in the order table wasn't known. Each try reveals the
    /// bar once, so there are few.
    private var entryRetries: [CGWindowID: Int] = [:]
    private static let maxEntryRetries = 2
    private static let entrySettle: Duration = .seconds(12)

    /// When icons the user arranged appear (an app relaunched, or Frost itself launched), reveals the bar
    /// once, reads which band each one is in and moves the ones the system put elsewhere back
    /// (`restoreRelaunchedItemsWhileRevealed`). Reveals only when a remembered icon needs checking, and only when
    /// nobody is using the menu bar: collapsed, the Frost Bar closed, no menu open, no mouse button held, no other
    /// move, the user present, and Frost's own items placed this launch.
    private func keepArrangedSections() async {
        let own = sections.accessibilityDividers?.all ?? []
        let triage = ArrangedSectionKeeper.triage(items: scanner.items, own: own, checked: arrangedChecked,
                                                  skipping: Set(store.keeper.pendingReturns.keys),
                                                  remembered: { self.rememberedSectionToKeep(of: $0) },
                                                  isNew: { self.isNewIcon($0) })
        arrangedChecked.formUnion(triage.settled)
        guard !triage.candidates.isEmpty else { return }
        let ids = Set(triage.candidates.map(\.windowID))
        if ids != arrangedCandidates {
            arrangedCandidates = ids
            arrangedCandidatesSince = .now
        }
        let waited = ContinuousClock.now - arrangedCandidatesSince
        let settle = ids.contains { entryRetries[$0] != nil } ? Self.entrySettle : Self.arrangedSettle
        if waited < settle {
            schedule(after: settle - waited)
            return
        }
        guard sections.hasPlacedOwnItems, !mover.isBusy, !mover.isShuttingDown,
              !UserMouseButtons.isAnyHeld, !isPaused(), !presence.isAway, !ItemClicker.isMenuOnScreen() else {
            schedule(after: Self.retryDelay)
            return
        }
        let newCount = triage.candidates.filter { self.isNewIcon($0) }.count
        FrostLog.newItems.notice("""
            checking \(ids.count, privacy: .public) item(s) that appeared (\(newCount, privacy: .public) new), in a \
            revealed menu bar
            """)
        // Not inheriting cancellation (`evaluate`): the rescans during the reveal re-trigger
        // `observe`, which cancels the evaluation task.
        await Task { @MainActor in
            do {
                try await self.mover.transaction {
                    await self.sections.revealingForMove {
                        await self.restoreRelaunchedItems(givingUpIfUnreadable: true)
                    }
                }
            } catch {
                FrostLog.newItems.notice("arranged items not checked yet (\(error, privacy: .public)); trying again later")
            }
        }.value
        // A batch cut short (a mouse button, the Frost Bar opening, another move) leaves icons unchecked.
        let left = ArrangedSectionKeeper.triage(items: scanner.items, own: own, checked: arrangedChecked,
                                                skipping: Set(store.keeper.pendingReturns.keys),
                                                remembered: { self.rememberedSectionToKeep(of: $0) },
                                                isNew: { self.isNewIcon($0) })
        if !left.candidates.isEmpty, !mover.isShuttingDown { schedule(after: Self.retryDelay) }
    }

    /// Moves icons the system re-added outside the section the user arranged them in back into it
    /// (`ArrangedSectionKeeper`). Must run with every icon drawn (`SectionController.revealingForMove`); opens its own
    /// move transaction, and does nothing when one is running or the setting is off. Called by
    /// `SectionController.alignAccessibilityBoundaries` before it aligns the dividers (Frost's launch, and with the
    /// layout editor closed).
    func restoreRelaunchedItemsWhileRevealed() async {
        guard permissions.canManageItems, !isPaused(), !presence.isAway else { return }
        do {
            try await mover.transaction { await restoreRelaunchedItems(givingUpIfUnreadable: false) }
        } catch {
            FrostLog.newItems.notice("arranged items not checked while aligning (\(error, privacy: .public))")
        }
    }

    /// The moves themselves; inside a move transaction, with the bar revealed.
    ///
    /// `givingUpIfUnreadable`: when the bands can't be read (Frost's own items out of order), mark the icons waiting
    /// for a check as checked, so a bar Frost can't read never costs a reveal every few seconds. Not while aligning:
    /// the alignment that follows is what puts the dividers back in order, and the next check can then succeed.
    private func restoreRelaunchedItems(givingUpIfUnreadable: Bool) async {
        guard let dividers = sections.accessibilityDividers else { return }
        await scanner.refreshItems()
        let skipping = Set(store.keeper.pendingReturns.keys)
        guard let decision = ArrangedSectionKeeper.decide(items: scanner.items, dividers: dividers,
                                                          checked: arrangedChecked, skipping: skipping,
                                                          remembered: { self.rememberedSectionToKeep(of: $0) },
                                                          isNew: { self.isNewIcon($0) })
        else {
            FrostLog.newItems.notice("""
                not checking arranged items: Menubar Manager's dividers are not in their usual order in the revealed menu bar
                """)
            if givingUpIfUnreadable {
                let triage = ArrangedSectionKeeper.triage(items: scanner.items, own: dividers.all,
                                                          checked: arrangedChecked, skipping: skipping,
                                                          remembered: { self.rememberedSectionToKeep(of: $0) },
                                                          isNew: { self.isNewIcon($0) })
                arrangedChecked.formUnion(triage.candidates.map(\.windowID))
            }
            return
        }
        arrangedChecked.formUnion(decision.settled)
        // New icons the bar already has in Hidden or Visible: remembered there now (the others once moved).
        let moving = Set(decision.restores.map(\.item.windowID))
        for new in decision.newItems where !moving.contains(new.item.windowID) {
            recordNewIcon(new.item, in: new.section, reason: "the bar has it there")
        }
        var remaining = Set(decision.restores.map(\.item.windowID))
        for restore in decision.restores {
            let item = restore.item
            if let reason = Self.stopReason(isShuttingDown: mover.isShuttingDown,
                                            isMouseButtonPressed: UserMouseButtons.isAnyHeld,
                                            isPaused: isPaused(), isAway: presence.isAway) {
                FrostLog.newItems.notice("stopped moving arranged items back (\(reason, privacy: .public)); the rest are retried later")
                break
            }
            remaining.remove(item.windowID)
            // Checked whether or not the move works: a failed one is not retried (never fight the bar).
            arrangedChecked.insert(item.windowID)
            // Earlier moves of this batch changed the bar: read the bands again before choosing the anchor.
            await scanner.refreshItems()
            guard let bands = ArrangedSectionKeeper.physicalSections(of: scanner.items, dividers: dividers) else {
                FrostLog.newItems.notice("Menubar Manager's dividers moved out of order; not moving the remaining arranged items")
                break
            }
            if bands[item.windowID] == restore.to {
                if restore.isNew { recordNewIcon(item, in: restore.to, reason: "the bar has it there") }
                continue
            }
            let destination = ArrangedSectionKeeper.destination(for: restore.to, items: scanner.items, bands: bands,
                                                                dividers: dividers, excluding: remaining)
            do {
                try await mover.move(item.windowID, to: destination, waitingForEntry: false)
                if restore.isNew {
                    recordNewIcon(item, in: restore.to, reason: """
                        moved out of \(restore.from?.rawValue ?? "between a divider and its pair") \
                        (\(String(describing: destination)))
                        """)
                    continue
                }
                FrostLog.newItems.notice("""
                    moved \(item.bundleID ?? "?", privacy: .public) (\(item.identityKey ?? "?", privacy: .private)) \
                    back to \(restore.to.rawValue, privacy: .public) \
                    (\(String(describing: destination), privacy: .public)): its app re-added it \
                    \(restore.from?.rawValue ?? "between a divider and its pair", privacy: .public)
                    """)
            } catch ItemMoveError.mouseButtonHeld {
                // Nothing was posted: retry this one later.
                arrangedChecked.remove(item.windowID)
                FrostLog.newItems.notice("stopped moving arranged items back (a mouse button is held); retried later")
                break
            } catch is CancellationError {
                arrangedChecked.remove(item.windowID)
                break
            } catch ItemMoveError.entryUnknown where entryRetries[item.windowID, default: 0] < Self.maxEntryRetries {
                // macOS hasn't written the new icon's place yet: look again once it has.
                entryRetries[item.windowID, default: 0] += 1
                arrangedCandidatesSince = .now
                arrangedChecked.remove(item.windowID)
                FrostLog.newItems.notice("an icon that appeared has no known entry yet; trying again later")
            } catch {
                FrostLog.newItems.error("""
                    failed to move \(item.bundleID ?? "?", privacy: .public) back to \
                    \(restore.to.rawValue, privacy: .public): \(error, privacy: .public)
                    """)
                // A new icon is remembered where it stayed, so the Frost Bar and the layout editor list it there.
                if restore.isNew, let from = restore.from {
                    recordNewIcon(item, in: from, reason: "moving it to \(restore.to.rawValue) failed")
                }
            }
        }
    }

    /// The section an icon goes back to when its app re-adds it elsewhere: the remembered one while "Keep icons in
    /// their sections" is on, none otherwise (accepted where it is).
    private func rememberedSectionToKeep(of item: MenuBarItem) -> MenuBarSection? {
        preferences.keepItemSections ? rememberedSection(of: item) : nil
    }

    /// A new app's icon (`ItemMemoryStore.isNewOnArrangedBar`), which gets a section whatever the setting.
    private func isNewIcon(_ item: MenuBarItem) -> Bool {
        store.isNewOnArrangedBar(item, among: scanner.items)
    }

    private func recordNewIcon(_ item: MenuBarItem, in section: MenuBarSection, reason: String) {
        guard store.recordArranged(item, in: section, among: scanner.items) else { return }
        FrostLog.newItems.notice("""
            new item \(item.bundleID ?? "?", privacy: .public) (\(item.identityKey ?? "?", privacy: .private)) \
            goes in \(section.rawValue, privacy: .public): \(reason, privacy: .public)
            """)
    }

    /// The section the user keeps `item` in, as remembered from an earlier drop (`ItemMemoryStore`); nil when
    /// Frost has never been told. This is the only source of the sections: the bar itself doesn't report
    /// which icons it draws.
    func rememberedSection(of item: MenuBarItem) -> MenuBarSection? {
        guard let identity = item.identity else { return nil }
        return store.keeper.memory[identity]
    }

    /// Every remembered section (`UnreportedItems`).
    var rememberedSections: [ItemIdentity: MenuBarSection] { store.keeper.memory }

    /// The user dropped `item` into `section` in the layout editor and the move succeeded: remember it.
    func recordDrop(_ item: MenuBarItem, in section: MenuBarSection) {
        guard store.record(item, in: section, among: scanner.items) else {
            FrostLog.newItems.notice("""
                not remembering the section of dropped item \(item.windowID): \
                its identity is unknown or shared with another item
                """)
            return
        }
        FrostLog.newItems.notice("""
            remembering \(item.bundleID ?? "?", privacy: .public) (\(item.identityKey ?? "?", privacy: .private)) \
            in \(section.rawValue, privacy: .public): dropped in the layout editor
            """)
    }

    /// Why the rest of a batch must wait (nil = go on with the next item).
    private static func stopReason(isShuttingDown: Bool, isMouseButtonPressed: Bool, isPaused: Bool,
                                   isAway: Bool) -> String? {
        if isShuttingDown { return "Menubar Manager is quitting" }
        if isMouseButtonPressed { return "a mouse button is held" }
        if isPaused { return "the Icon Bar is open or forwarding a click" }
        if isAway { return "the user is away" }
        return nil
    }
}
