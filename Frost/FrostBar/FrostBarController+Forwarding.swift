import AppKit
import FrostCore

extension FrostBarController {
    // MARK: - Click forwarding

    /// An icon in the panel was clicked: close the panel, temporarily move the original icon into the Visible section
    /// (right of the Frost icon), click it, and move it back once its menu / popover closes. The whole flow is one move
    /// transaction, mutually exclusive with layout editor moves; if another transaction is running it waits for it (up
    /// to `moverWait`) before giving up on the click.
    ///
    /// The activation hand-off (`ActivationHandOff`) begins synchronously while handling the user's click event: only
    /// then does Frost's cooperative activation count as user intent.
    func activate(_ id: CGWindowID, click: ForwardedClick = .primary) {
        guard activationTask == nil else { return }
        endLingerRequested = false
        forwardTrace = ForwardTrace()
        close(reason: "click forward")
        let handOff = ActivationHandOff.begin(for: (app.scanner.items + app.unreportedItems).first { $0.windowID == id })
        forwardTrace?.mark("closed")
        activationTask = Task { [weak self] in
            guard let self else {
                handOff?.finish()
                return
            }
            self.forwardTrace?.mark("started")
            // The previous move-back failed and awaits a retry: retry now, or it would stay in the Visible section
            // after this move.
            await self.flushRestoreRetry()
            await self.forward(id, click: click, handOff: handOff)
            // On error (e.g. the move out failed) `clickAndWait` may not have run: make sure activation is handed back.
            handOff?.finish()
            self.forwardTrace = nil
            self.activationTask = nil
        }
    }

    /// How long a click forward waits for another move transaction to finish before it is dropped.
    private static let moverWait: Duration = .seconds(2)

    /// The current (or most recent) click forwarding task; tests and reopening the panel wait for it.
    var pendingActivation: Task<Void, Never>? { activationTask }

    /// Whether a click forward or move-back retry is still pending (quitting must wait for them, or a moved-out icon
    /// would stay in the Visible section).
    var hasPendingWork: Bool {
        activationTask != nil || restoreRetryTask != nil
    }

    /// Called before quitting: cancels a click forward waiting for its menu to close (it still moves back after
    /// cancellation; the menu wait has no limit, so this is the only way to end it), runs any pending move-back retry
    /// right away, and waits for both.
    func prepareForTermination() async {
        close(animated: false, reason: "quitting")
        if let activation = activationTask {
            activation.cancel()
            await activation.value
        }
        await flushRestoreRetry()
    }

    /// If a move-back retry is pending: skip the remaining delay, run it now, and wait for it.
    func flushRestoreRetry() async {
        guard let retry = restoreRetryTask else { return }
        retry.cancel()
        await retry.value
    }

    private func forward(_ id: CGWindowID, click: ForwardedClick, handOff: ActivationHandOff?) async {
        let mover = app.mover
        // Another transaction (an editor drop, a new-item placement) holds the mover: wait for it (bounded) instead of
        // silently dropping the user's click. No suspension point between the wait and `transaction`, so nothing can
        // slip in once it is idle.
        if mover.isBusy {
            FrostLog.frostBar.notice("activation waits for another move to finish")
            guard await mover.waitUntilIdle(timeout: Self.moverWait), !Task.isCancelled else {
                FrostLog.frostBar.error("activate dropped: another move was still in progress after \(Self.moverWait, privacy: .public)")
                return
            }
        }
        do {
            try await mover.transaction { try await self.moveOutClickAndRestore(id, click: click, handOff: handOff) }
        } catch ItemMoveError.busy {
            FrostLog.frostBar.notice("activate ignored: another move is in progress")
        } catch ItemMoveError.shuttingDown {
            FrostLog.frostBar.notice("activate ignored: Menubar Manager is quitting")
        } catch is CancellationError {
            // Only `prepareForTermination` cancels a forward; the icon has been moved back by now.
            FrostLog.frostBar.notice("activate ended early: Menubar Manager is quitting")
        } catch {
            FrostLog.frostBar.error("activate failed: \(error, privacy: .public)")
        }
    }

    /// Reveals the bar to find the exact icon and its neighbours, moves it past the app's icon, then collapses again before
    /// the real click. It stays there until the presentation and linger rules permit an exact return.
    ///
    /// The click itself is a HID event at the moved icon (`ItemClicker.click`).
    private func moveOutClickAndRestore(_ id: CGWindowID, click: ForwardedClick,
                                        handOff: ActivationHandOff?) async throws {
        let sections = app.sections
        guard !sections.isEditing else { throw FrostBarError.editing }
        guard CGPreflightPostEventAccess(), app.permissions.canManageItems else { throw FrostBarError.notAvailable }
        var plan: RestorePlan?
        var pending: ItemIdentity?
        var failure: Error?
        let baseline = ItemClicker.onscreenWindowIDs()
        do {
            try await sections.revealingForMove {
                forwardTrace?.mark("revealed")
                let item = try await settledItem(id, waitingUntilReported: true)
                forwardTrace?.mark("acquired")
                guard let controls = sections.controlWindows,
                      let original = RestorePlan.make(for: id, in: app.layout, controls: controls)
                else { throw FrostBarError.itemNotFound }
                // Persist before moving, using the existing return format. An ambiguous identity never starts input.
                guard let identity = app.newItems.notePendingReturn(of: item, in: app.layout)
                else { throw FrostBarError.itemNotFound }
                pending = identity
                plan = original
                try await app.mover.move(id, to: .rightOf(controls.icon))
                forwardTrace?.mark("moved")
            }
            forwardTrace?.mark("collapsed")
            let outcome = try await clickAndWait(id, click: click, handOff: handOff)
            if outcome == .closed || outcome == .notPresented { try await linger(id) }
            else { return } // An unresolved presentation must not be dragged away from the user.
        } catch {
            failure = error
        }
        if let plan {
            let restored = await Task { @MainActor in
                if failure is CancellationError { await self.closePresentation(of: id, openedAfter: baseline) }
                return await self.restore(plan)
            }.value
            if let restored {
                FrostLog.frostBar.error("restore failed: \(restored, privacy: .public); retrying in 1.5 s")
                scheduleRestoreRetry(plan)
            } else if let pending {
                app.newItems.completeReturn(pending)
            }
        }
        if let failure { throw failure }
    }

    /// Waits until the item can be clicked. A stable frame alone is insufficient: the same
    /// identity must positively hit at its current centre.
    private func settledItem(_ id: CGWindowID, waitingUntilReported: Bool = false) async throws -> MenuBarItem {
        let deadline = ContinuousClock.now + .seconds(2)
        var previous: CGRect?
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            await app.scanner.refreshItems()
            // An icon that was hidden can take a moment to be reported again after the reveal.
            guard let item = app.scanner.items.first(where: { $0.windowID == id }),
                  let pid = item.pid, let key = item.identityKey else {
                guard waitingUntilReported else { throw FrostBarError.itemNotFound }
                try await Task.sleep(for: .milliseconds(50))
                continue
            }
            let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
            let positive = await Task.detached { AXExtrasReader.isItemAt(point, pid: pid, identityKey: key) }.value
            if positive, previous == item.frame { return item }
            previous = positive ? item.frame : nil
            try await Task.sleep(for: .milliseconds(50))
        }
        throw FrostBarError.notOnScreen
    }

    /// Moves the item back into its slot and checks that it got there. Returns what went wrong, nil when it is back. A
    /// vanished item (its app quit) counts as success.
    func restore(_ plan: RestorePlan) async -> Error? {
        do {
            var identity: ItemIdentity?
            try await app.sections.revealingForMove {
                await app.scanner.refreshItems()
                guard let item = app.scanner.items.first(where: { $0.windowID == plan.itemID }) else { return }
                try await app.mover.move(plan.itemID, to: plan.destination(in: app.layout), waitingForEntry: false)
                await app.scanner.refreshItems()
                guard plan.isInPlace(in: app.layout) else { throw ItemMoveError.didNotMove }
                identity = item.identity
            }
            // A delayed retry must complete the persisted return too, but only after the slot was observed.
            if let identity { app.newItems.completeReturn(identity) }
            return nil
        } catch { return error }
    }

    /// After a failed move-back, tries once more in a new move transaction after `restoreRetryDelay`. Cancelling the task
    /// (quit, next click forward) skips the remaining delay and retries immediately.
    func scheduleRestoreRetry(_ plan: RestorePlan) {
        restoreRetryTask?.cancel()
        restoreRetryTask = Task { [weak self] in
            try? await Task.sleep(for: Self.restoreRetryDelay)
            // The retry itself runs in a task that doesn't inherit cancellation; cancelling only skips the delay.
            await Task { @MainActor [weak self] in await self?.retryRestore(plan) }.value
            self?.restoreRetryTask = nil
        }
    }

    private func retryRestore(_ plan: RestorePlan) async {
        // Wait up to 5 s for a running transaction (editor drag etc.) to finish.
        _ = await app.mover.waitUntilIdle(timeout: .seconds(5))
        do {
            // Putting the icon back is exactly what quitting waits for, so it may run while shutting down.
            try await app.mover.transaction(allowedDuringShutdown: true) {
                if let error = await restore(plan) { throw error }
            }
            FrostLog.frostBar.notice("delayed restore succeeded")
        } catch {
            FrostLog.frostBar.error("delayed restore failed: \(error, privacy: .public)")
        }
    }

    /// Clicks the item once its frame is stable and waits for its menu / popover to close (returns right away if
    /// nothing opens within 1 s). Menus have no wait limit (they always close when the user clicks elsewhere);
    /// popovers / panels wait up to 60 s (some don't close on an outside click), see `ItemClicker.closeWaitLimit`.
    /// When Frost quits, `prepareForTermination` cancels the wait and the item is moved back as usual.
    ///
    /// Activation hand-off: when a non-menu presentation is detected, activation goes to that app
    /// (`handOff.activateTarget()`; menus are not handed off, see `ActivationHandOff`), and after the wait it's handed
    /// back if Frost is still frontmost (`handOff.finish()`). While waiting, `OutsideClickFallback` handles non-menu
    /// presentations that don't close on an outside click: Esc -> click the item again -> give up waiting.
    private func clickAndWait(_ id: CGWindowID, click: ForwardedClick, handOff: ActivationHandOff?)
        async throws -> PresentationOutcome {
        defer { handOff?.finish() }
        let item = try await settledItem(id)
        forwardTrace?.mark("resolved")
        let baseline = ItemClicker.onscreenWindowIDs()
        let fallback = OutsideClickFallback(item: item, baseline: baseline)
        // Every exit path (closed, abandoned, timed out, cancelled, error) removes the mouse monitors.
        defer { fallback?.stop() }
        // The pointer rests on the item from now on: it doesn't jump back to the tile, and it keeps the linger
        // going until the user moves away.
        if let point = CursorPlacement.restingPoint(forClickOn: item.frame, cursor: CGEvent(source: nil)?.location) {
            CGWarpMouseCursorPosition(point)
        }
        forwardTrace?.mark("click")
        try await ItemClicker.click(item, kind: click)
        forwardTrace?.mark("clicked")
        if let trace = forwardTrace {
            FrostLog.frostBar.notice("""
                click forward (\(click.logName, privacy: .public)) of \(id, privacy: .public): \
                \(trace.description, privacy: .public)
                """)
            forwardTrace = nil
        }
        let hooks = Self.nonMenuHooks(fallback: fallback, handOff: handOff)
        let outcome = try await ItemClicker.waitForPresentationToClose(baseline: baseline, ownerPID: item.pid,
                                                                       nonMenuHooks: hooks)
        if outcome == .timedOut || outcome == .abandoned {
            FrostLog.frostBar.notice("presentation of item \(id): \(String(describing: outcome), privacy: .public); restoring the icon")
        }
        fallback?.stop()
        // The presentation is over: hand activation back early (no need to wait for the move back).
        handOff?.finish()
        // Take a new picture while the item is in the Visible section with its menu closed (no pressed highlight); once
        // it is hidden again it can't be captured. Skipped when the Frost Bar is waiting to open.
        // The read is awaited: a counter is often wider by now, and a picture at its old frame is thrown away.
        if app.permissions.canCaptureImages, !endLingerRequested {
            await app.scanner.refreshItems()
            if let fresh = app.scanner.items.first(where: { $0.windowID == id && $0.isOnScreen }) {
                await app.capturer.capture([fresh])
            }
        }
        return outcome
    }

    // MARK: - Linger

    /// After the forwarded click's presentation closed, keeps the item in the Visible section while the user is still
    /// using it there (pointer on it, clicking it again for its other menu), so a follow-up click doesn't hit an
    /// empty slot, and moves it back shortly after that so the Frost icon returns to where the user expects it. Decisions:
    /// `ForwardLinger`; this polls every 100 ms. Ends at once when the Frost Bar reopens or the layout editor opens; while the
    /// user is away it pauses (no moves). Quitting cancels the task, and the caller closes any open presentation and moves the item back as usual.
    private func linger(_ id: CGWindowID) async throws {
        let pid = app.scanner.items.first { $0.windowID == id }?.pid
        var state = ForwardLinger(start: .now)
        var baseline = ItemClicker.onscreenWindowIDs()
        let watcher = ItemClickWatcher()
        defer { watcher.stop() }
        while true {
            if endLingerRequested || app.sections.isEditing {
                FrostLog.frostBar.notice("linger of item \(id, privacy: .public) ended early; moving it back")
                return
            }
            try await Task.sleep(for: Self.lingerPoll)
            // The app quit (item gone): nothing to keep out.
            guard let frame = try? await settledItem(id).frame else {
                try Task.checkCancellation()
                return
            }
            watcher.frame = frame
            if app.presence.isAway { continue }
            let presentation = ItemClicker.presentation(excluding: baseline, ownerPID: pid)
            let sample = ForwardLinger.Sample(
                time: .now, isPointerOverItem: ForwardLinger.pointerRegion(of: frame).contains(Self.cgPointer()),
                isMouseButtonHeld: UserMouseButtons.isAnyHeld, clickedItem: watcher.consumeClick(),
                isPresentationOpen: !presentation.windows.isEmpty, isMenuOpen: presentation.containsMenu)
            if case .restore(let reason) = state.update(sample) {
                FrostLog.frostBar.debug("""
                    linger end: pointer \(String(describing: Self.cgPointer()), privacy: .public), \
                    item \(String(describing: frame), privacy: .public)
                    """)
                FrostLog.frostBar.notice("""
                    linger of item \(id, privacy: .public) over (\(reason.rawValue, privacy: .public)); moving it back
                    """)
                return
            }
            if state.acceptsNewBaseline, presentation.windows.isEmpty { baseline = ItemClicker.onscreenWindowIDs() }
        }
    }

    private static let lingerPoll: Duration = .milliseconds(100)

    /// The pointer in CG global coordinates (top-left origin).
    private static func cgPointer() -> CGPoint {
        ScreenCoordinates.cgPoint(fromAppKit: NSEvent.mouseLocation)
    }

    /// When a non-menu presentation appears: hand activation to its app, then install the outside-click fallback
    /// monitors.
    private static func nonMenuHooks(fallback: OutsideClickFallback?, handOff: ActivationHandOff?)
        -> NonMenuPresentationHooks {
        let fallbackHooks = fallback?.hooks
        return NonMenuPresentationHooks(
            presented: { windows in
                await handOff?.activateTarget()
                await fallbackHooks?.presented(windows)
            },
            poll: { isFading in await fallbackHooks?.poll(isFading) ?? false })
    }

    /// Quitting cancels the wait for a forwarded click's menu / popover while it may still be open. Moving the icon back
    /// would leave it hanging where the icon was, so close it first: with Esc, as a user would.
    private func closePresentation(of id: CGWindowID, openedAfter baseline: Set<CGWindowID>) async {
        guard let pid = app.scanner.items.first(where: { $0.windowID == id })?.pid,
              !ItemClicker.newWindows(ownedBy: pid, excluding: baseline).isEmpty else { return }
        FrostLog.frostBar.notice("closing the presentation of item \(id) before moving it back")
        ItemClicker.postEscape(toPID: pid)
        await waitUntilDismissed(pid: pid, baseline: baseline)
    }

    /// Waits until all of the app's windows outside `baseline` are gone (up to 1 s; a closed menu's window disappears
    /// in ~0.25 s, a popover's in ~0.5 s).
    private func waitUntilDismissed(pid: pid_t, baseline: Set<CGWindowID>) async {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(1)
        while clock.now < deadline, !ItemClicker.newWindows(ownedBy: pid, excluding: baseline).isEmpty {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

/// Watches for the user's mouse-downs (left or right) on a lingering item's frame (global monitor: the item belongs to
/// another app; local monitor: in case Frost is frontmost). Frost's own synthetic events are ignored.
@MainActor
private final class ItemClickWatcher {
    /// The item's current frame (CG global coordinates); nil = not known yet.
    var frame: CGRect?
    private var clicked = false
    private var monitors = EventMonitors()

    init() {
        monitors.add(matching: [.leftMouseDown, .rightMouseDown], global: { [weak self] event in self?.mouseDown(event) })
    }

    /// Whether the item was clicked since the last call.
    func consumeClick() -> Bool {
        defer { clicked = false }
        return clicked
    }

    func stop() {
        monitors.removeAll()
    }

    private func mouseDown(_ event: NSEvent) {
        guard !SyntheticEvents.isPostedByFrost(event), let frame else { return }
        // The event's own location (the pointer may have moved on by now).
        let point = ScreenCoordinates.cgPoint(fromAppKit: event.screenLocation)
        if frame.contains(point) { clicked = true }
    }
}
