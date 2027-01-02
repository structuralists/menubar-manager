import AppKit

public enum ItemMoveError: Error, Equatable, Sendable {
    case itemNotFound
    case targetNotFound
    case immovable
    case didNotMove
    /// It isn't known which entry of the order table is the item's or its neighbour's, so nothing was moved.
    case entryUnknown
    /// macOS doesn't lay the bar out again when the order table changes, so no icon can be moved.
    case orderIgnored
    /// Another move transaction (an editor drag-and-drop or a Frost Bar click forward) is in progress.
    case busy
    /// Frost is quitting (`ItemMover.beginShutdown`): no new move transaction may start, so the app never exits in
    /// the middle of a move that a queued drop or a relaunched icon started right before the quit.
    case shuttingDown
    /// The user kept a mouse button held for longer than `ItemMover.mouseReleaseTimeout`: nothing was moved.
    case mouseButtonHeld
}

/// Moves menu bar items by changing their numbers in the order table macOS keeps (`MenuBarOrderTable`), and reads the
/// order back from Accessibility: only the observed order counts as success. No mouse events are posted.
@MainActor
public final class ItemMover {
    /// Window IDs of Frost's own items, injected by the app layer.
    public var controlWindows: () -> FrostControlWindows? = { nil }

    /// Whether the user holds a mouse button (injectable for tests). They may be dragging an icon themselves, so every
    /// attempt first waits for the buttons to be released (`waitForMouseButtonsReleased`).
    public var isMouseButtonHeld: () -> Bool = { UserMouseButtons.isAnyHeld }

    public var maxAttempts = 3

    /// Whether a move transaction is in progress. `@MainActor` only prevents concurrent access; it doesn't keep a
    /// whole transaction spanning awaits from being interleaved, so every move (including Frost Bar's entire
    /// "move out → click → move back" flow) must be wrapped in `transaction`.
    public private(set) var isBusy = false

    /// Frost is quitting (`beginShutdown`): new transactions throw `.shuttingDown` unless they are the move-back
    /// work quitting itself runs, and every move gets at most `shutdownMaxAttempts` attempts so quitting stays
    /// responsive.
    public private(set) var isShuttingDown = false
    /// Attempts per move once shutting down (instead of `maxAttempts`).
    public var shutdownMaxAttempts = 1

    /// The live item list (`MenuBarItemScanner.items`) and a way to force a fresh read.
    public var axItems: () -> [MenuBarItem] = { [] }
    public var axRefresh: () async -> Void = {}

    /// The order table and the pairs of icons and entries. Replaced in tests.
    var readOrderTable: () -> [String: Double]? = MenuBarOrderTable.read
    var writeOrderTable: ([String: Double]) -> Bool = MenuBarOrderTable.write
    var orderTableNames = OrderTableNames.shared
    /// macOS didn't apply the last change to the order table. That happens when its preferences service restarts:
    /// `MenuBarAgent` then doesn't hear about changes until it restarts too, for example at the next login.
    public private(set) var isOrderIgnored = false

    public init() {}

    /// Runs a move transaction exclusively; throws `.busy` immediately if one is already in progress (the caller
    /// decides: the layout editor and the Frost Bar click forward wait for `isBusy` to become false first, see
    /// `waitUntilIdle`). Once shutting down, throws `.shuttingDown` unless `allowedDuringShutdown` (moving an icon
    /// back to its section while quitting).
    public func transaction<T>(allowedDuringShutdown: Bool = false, _ body: () async throws -> T) async throws -> T {
        guard !isShuttingDown || allowedDuringShutdown else { throw ItemMoveError.shuttingDown }
        guard !isBusy else { throw ItemMoveError.busy }
        isBusy = true
        defer { isBusy = false }
        return try await body()
    }

    /// Frost is about to quit: from now on only transactions `allowedDuringShutdown` may start. Irreversible.
    public func beginShutdown() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        FrostLog.mover.notice("shutting down: no new move transactions")
    }

    /// Waits (polling every `poll`) until no transaction is running; returns false if one is still running after
    /// `timeout` (or when the waiting task is cancelled while one is running). Callers that then start a
    /// transaction must not suspend between this returning true and calling `transaction`, so nothing can slip in.
    public func waitUntilIdle(timeout: Duration, poll: Duration = .milliseconds(50)) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while isBusy {
            guard clock.now < deadline else { return false }
            do { try await Task.sleep(for: poll) } catch { return !isBusy }
        }
        return true
    }

    /// Moves the item to `destination`, trying up to `maxAttempts` times (`shutdownMaxAttempts` while quitting).
    ///
    /// The caller reveals both sections first: a hidden item keeps reporting its old frame, and the destination's
    /// neighbours have to be where they are drawn.
    ///
    /// Every attempt: read the current order from Accessibility, stop if the item is already where it belongs, write
    /// the order table, then read the order back until the item is next to the target.
    ///
    /// Must be called inside `transaction` (`assert(isBusy)` in debug). Throws `CancellationError` when the task is
    /// cancelled. `waitingForEntry`: wait for an icon that just appeared to get its entry in the order table.
    public func move(_ itemID: CGWindowID, to destination: MoveDestination, waitingForEntry: Bool = true) async throws {
        assert(isBusy, "ItemMover.move must be called inside transaction")
        let entryWait: Duration = waitingForEntry ? Self.entryTimeout : .zero
        var attempt = 0
        while attempt < (isShuttingDown ? min(maxAttempts, shutdownMaxAttempts) : maxAttempts) {
            attempt += 1
            try Task.checkCancellation()
            try await waitForMouseButtonsReleased(timeout: Self.mouseReleaseTimeout(isShuttingDown: isShuttingDown))
            await axRefresh()
            let items = axItems()
            guard let item = items.first(where: { $0.windowID == itemID }) else { throw ItemMoveError.itemNotFound }
            guard item.isMovable else { throw ItemMoveError.immovable }
            guard let target = items.first(where: { $0.windowID == destination.targetWindowID })
            else {
                FrostLog.mover.error("""
                    target of \(String(describing: destination), privacy: .public) is not among the \
                    \(items.count, privacy: .public) items the bar reports
                    """)
                throw ItemMoveError.targetNotFound
            }
            let frames = Self.frames(of: items)
            if Self.hasArrived(itemID, destination, frames: frames, controls: controlWindows()) { return }

            let controls = controlWindows()
            var table = readOrderTable() ?? [:]
            func tableKey(_ wanted: MenuBarItem) -> String? {
                for name in OwnItemNames.all
                where AXMenuBarInventory.ownWindowID(autosaveName: name) == wanted.windowID {
                    return MenuBarOrderTable.ownKey(autosaveName: name, in: table)
                }
                return orderTableNames.entry(of: wanted, among: items, in: table)
            }
            let side: MenuBarOrderTable.Side = if case .leftOf = destination { .left } else { .right }
            var itemKey = tableKey(item), targetKey = tableKey(target)
            // An icon that just appeared gets paired once macOS has written the table, about ten seconds later.
            let deadline = ContinuousClock.now + entryWait
            while itemKey == nil || targetKey == nil, ContinuousClock.now < deadline, !isShuttingDown {
                try await Task.sleep(for: .milliseconds(500))
                await axRefresh()
                table = readOrderTable() ?? [:]
                itemKey = tableKey(item)
                targetKey = tableKey(target)
            }
            guard let itemKey, let targetKey else {
                FrostLog.mover.notice("""
                    order table: no certain entry for \(itemKey == nil ? itemID : destination.targetWindowID, privacy: .public); \
                    nothing was moved
                    """)
                throw ItemMoveError.entryUnknown
            }
            let before = table[itemKey]
            let wrote = MenuBarOrderTable.placing(itemKey, side, of: targetKey, in: table).map(writeOrderTable) ?? false
            FrostLog.mover.notice("""
                order table: \(itemKey, privacy: .public) \(String(describing: side), privacy: .public) \
                of \(targetKey, privacy: .public), written: \(wrote, privacy: .public)
                """)
            if wrote {
                let isInPlace = { Self.hasArrived(itemID, destination, frames: Self.frames(of: self.axItems()), controls: controls) }
                if await waitForOrder(isInPlace) {
                    isOrderIgnored = false
                    FrostLog.mover.notice("order table: verified")
                    return
                }
                let order = Self.order(of: items), newOrder = Self.order(of: axItems())
                restoreOrder(of: itemKey, to: before)
                if Self.didAnotherMove(than: itemID, from: order, to: newOrder) {
                    orderTableNames.forget(itemKey)
                } else if order == newOrder {
                    await checkOrderIsApplied()
                    if isOrderIgnored { throw ItemMoveError.orderIgnored }
                    orderTableNames.doubt(itemKey)
                }
            }
        }
        throw ItemMoveError.didNotMove
    }

    /// Whether macOS applies changes to the order table, tried on the app's own Hidden divider: its entry is certain, and
    /// swapping its two halves can't be seen. Sets `isOrderIgnored`, or leaves it when that can't be tried.
    public func checkOrderIsApplied() async {
        let divider = OwnItemNames.hiddenDivider, pair = divider + OwnItemNames.pairSuffix
        let ids = (AXMenuBarInventory.ownWindowID(autosaveName: divider), AXMenuBarInventory.ownWindowID(autosaveName: pair))
        /// Whether the pair is left of the divider; nil when either isn't there.
        func isPairLeft() -> Bool? {
            let frames = Self.frames(of: axItems())
            guard let divider = frames[ids.0], let pair = frames[ids.1] else { return nil }
            return pair.midX < divider.midX
        }
        await axRefresh()
        guard let table = readOrderTable(), let wasLeft = isPairLeft(),
              let dividerKey = MenuBarOrderTable.ownKey(autosaveName: divider, in: table),
              let pairKey = MenuBarOrderTable.ownKey(autosaveName: pair, in: table), let before = table[pairKey],
              let swapped = MenuBarOrderTable.placing(pairKey, wasLeft ? .right : .left, of: dividerKey, in: table),
              writeOrderTable(swapped) else { return }
        isOrderIgnored = !(await waitForOrder { isPairLeft() == !wasLeft })
        restoreOrder(of: pairKey, to: before)
        if isOrderIgnored {
            FrostLog.mover.error("order table: macOS doesn't apply changes to it")
        } else {
            _ = await waitForOrder { isPairLeft() == wasLeft }
        }
    }

    /// Waits up to 1.5 seconds for macOS to lay the bar out again.
    private func waitForOrder(_ isReached: () -> Bool) async -> Bool {
        for _ in 0..<15 {
            try? await Task.sleep(for: orderPoll)
            await axRefresh()
            if isReached() { return true }
        }
        return false
    }

    var orderPoll: Duration = .milliseconds(100)

    /// Gives an entry its earlier number back.
    private func restoreOrder(of entry: String, to position: Double?) {
        guard var table = readOrderTable() else { return }
        table[entry] = position
        _ = writeOrderTable(table)
    }

    private nonisolated static func order(of items: [MenuBarItem]) -> [CGWindowID] {
        items.filter { $0.frame.width > 0 }.sorted { ($0.frame.midX, $0.windowID) < ($1.frame.midX, $1.windowID) }
            .map(\.windowID)
    }

    /// Whether the icons other than `itemID` changed places. Icons that came or went meanwhile don't count.
    nonisolated static func didAnotherMove(than itemID: CGWindowID, from old: [CGWindowID], to new: [CGWindowID]) -> Bool {
        let common = Set(old).intersection(new).subtracting([itemID])
        return old.filter(common.contains) != new.filter(common.contains)
    }

    /// How long a move waits for an entry to be known.
    static let entryTimeout: Duration = .seconds(12)

    /// Whether the item has reached its destination.
    ///
    /// Same rule as `isSatisfied` when the destination is another icon: the item has to end up next to it. A drop
    /// at the *end* of a section is resolved against one of Frost's own dividers instead, and that divider is
    /// an *invisible 8 pt line* while the editor is open: "immediately beside it" is stricter than the bar can
    /// express there, so the check is the one the user actually asked for — the item is the last one of that section,
    /// i.e. it is left of the divider and no other icon of the user's sits between the two.
    ///
    /// "Anywhere left of the divider" would be wrong in both directions: an icon that is already in the Hidden
    /// section would count as arrived wherever it is (a drop that should move it to the end would report success
    /// without moving anything), and an icon that failed to leave a band wouldn't be noticed.
    nonisolated static func hasArrived(_ itemID: CGWindowID, _ destination: MoveDestination,
                                       frames: [CGWindowID: CGRect], controls: FrostControlWindows?) -> Bool {
        guard let controls,
              destination.targetWindowID == controls.hiddenSeparator
                || destination.targetWindowID == controls.alwaysHiddenSeparator,
              let item = frames[itemID], let divider = frames[destination.targetWindowID],
              item.midX < divider.midX
        else { return isSatisfied(itemID, destination, frames: frames) }
        return !frames.contains { id, frame in
            id != itemID && !controls.all.contains(id) && frame.width > 0
                && frame.midX > item.midX && frame.midX < divider.midX
        }
    }

    /// Waits (polling every `poll`) while the user holds a mouse button; throws `.mouseButtonHeld` if still held after
    /// `timeout`, `CancellationError` when cancelled.
    func waitForMouseButtonsReleased(timeout: Duration, poll: Duration = .milliseconds(20)) async throws {
        guard isMouseButtonHeld() else { return }
        FrostLog.mover.notice("waiting for the mouse button to be released before the next move")
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while isMouseButtonHeld() {
            guard clock.now < deadline else { throw ItemMoveError.mouseButtonHeld }
            try await Task.sleep(for: poll)
        }
    }

    /// How long a move waits for the user to let go of a mouse button: as long as a deliberate drag takes, but briefly
    /// while quitting (which gives up after a few seconds anyway).
    public nonisolated static func mouseReleaseTimeout(isShuttingDown: Bool) -> Duration {
        isShuttingDown ? .seconds(1) : .seconds(30)
    }

    // MARK: - Pure logic (unit tested)

    /// Whether the item is already immediately left/right of the target (sorted by minX; `frames` holds every
    /// item on the menu bar).
    nonisolated static func isSatisfied(_ itemID: CGWindowID, _ destination: MoveDestination,
                                        frames: [CGWindowID: CGRect]) -> Bool {
        let ordered = frames.sorted { ($0.value.minX, $0.key) < ($1.value.minX, $1.key) }.map(\.key)
        guard let i = ordered.firstIndex(of: itemID) else { return false }
        switch destination {
        case .leftOf(let id): return i + 1 < ordered.count && ordered[i + 1] == id
        case .rightOf(let id): return i > 0 && ordered[i - 1] == id
        }
    }

    /// Items the bar has no room for, e.g. under the notch: not on screen, yet their frame is still within the
    /// horizontal range of the display.
    public nonisolated static func isObscured(_ item: MenuBarItem, displayBounds: CGRect) -> Bool {
        !item.isOnScreen && item.frame.maxX > displayBounds.minX
    }

    nonisolated static func frames(of items: [MenuBarItem]) -> [CGWindowID: CGRect] {
        Dictionary(items.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { a, _ in a })
    }
}
