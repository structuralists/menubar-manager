import AppKit
import FrostCore
import SwiftUI

enum FrostBarError: Error {
    /// The layout editor is open: the menu bar is in editing mode, so no click forwarding.
    case editing
    /// Frost's own control items can't be found.
    case controlsMissing
    case itemNotFound
    /// The item is still off screen after moving it out (e.g. the Visible section is full, or it's under the notch):
    /// a click would open in the wrong place.
    case notOnScreen
    /// The requested click or its required input capability is unavailable.
    case notAvailable
}

/// Frost Bar: a glass panel dropping down from the Frost icon that shows the Hidden section's icons in a grid (plus the
/// Always Hidden section below it with ⌥). Clicking an icon temporarily moves the original into the Visible section,
/// clicks it (a right / Control click forwards a right click, a ⌥-click a left click with Option), waits for its menu /
/// popover to close, lingers while the user is still using the item in the menu bar (`ForwardLinger`), then moves it
/// back.
///
/// Hidden items can't be captured, so the panel shows their saved pictures. New ones are taken whenever the items are on
/// screen anyway: in the layout editor, and after a menu opened from the panel has closed. A picture can be out of date
/// until then.
///
/// Files: this one opens, closes and positions the panel; `FrostBarController+Forwarding.swift` has click forwarding,
/// the linger and moving items back.
@MainActor
final class FrostBarController {
    let model: FrostBarModel

    let app: AppModel
    var panel: FrostBarPanel?
    private var hostingView: FrostBarHostingView?

    private(set) var isOpen = false
    private var monitors = EventMonitors()
    private var observers: [NSObjectProtocol] = []
    private var isPollingPermissions = false
    /// Incremented on every presentation; a leftover observation callback from an earlier presentation sees the
    /// mismatch and doesn't re-register (so repeated opens don't stack observation chains).
    private var presentation = 0
    #if DEBUG
    private var openCount = 0
    #endif

    private var openTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    var activationTask: Task<Void, Never>?
    var refreshTask: Task<Void, Never>?
    /// A delayed retry scheduled after a failed move-back (runs in its own move transaction).
    var restoreRetryTask: Task<Void, Never>?
    static let restoreRetryDelay: Duration = .milliseconds(1500)

    /// Milestones of the click forward in progress, logged once the item has been clicked.
    var forwardTrace: ForwardTrace?
    /// The tile under the pointer (right clicks go to it, see `FrostBarPanel.onSecondaryClick`).
    private var hoveredTile: CGWindowID?
    /// The display setup when screen parameters last changed it (`DisplayConfiguration`).
    private var displayConfiguration = DisplayConfiguration.current
    /// Set when the item of a finished click forward must stop lingering in the Visible section (the Frost Bar
    /// reopens); quitting cancels the forward instead.
    var endLingerRequested = false
    init(app: AppModel) {
        self.app = app
        model = FrostBarModel(app: app)

        let workspace = NSWorkspace.shared.notificationCenter
        app.mover.milestone = { [weak self] label, instant in self?.forwardTrace?.mark(label, at: instant) }
        observers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                guard FrostBarIconClick.closesOnSpaceChange(shownAt: self.shownAt, now: .now) else {
                    let phase = self.shownAt == nil ? "still opening" : "just appeared"
                    FrostLog.frostBar.notice("""
                        active Space changed while the Icon Bar is \(phase, privacy: .public); keeping it open (the \
                        panel is on every Space)
                        """)
                    return
                }
                self.close(animated: false, reason: "active Space changed")
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Ignore notifications that change nothing Frost depends on (the Dock changing size).
                guard let self else { return }
                let current = DisplayConfiguration.current
                guard current != self.displayConfiguration else { return }
                self.displayConfiguration = current
                self.app.capturer.contentCache.invalidate()
                self.close(animated: false, reason: "screen parameters changed")
            }
        })
        // Displays asleep, screen locked, another user's session: nobody can see the panel, so close it. The user
        // reopens it when back.
        observers.append(NotificationCenter.default.addObserver(
            forName: UserPresenceMonitor.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.app.presence.isAway, self.isOpen else { return }
                self.close(animated: false, reason: "user away")
            }
        })
    }

    // MARK: - Open / close

    /// The Frost icon was clicked. While the panel is open, a plain click always closes
    /// it (one click, whatever the ⌥ state it was opened with); a ⌥-click shows / hides the Always Hidden section
    /// instead (a short fade and height change, see `FrostBarContent`). While the panel is still opening (waiting for a
    /// lingering item to move back) or has only just appeared, a click doesn't close it (`FrostBarIconClick`).
    func toggle(showAlwaysHidden: Bool) {
        let phase: FrostBarIconClick.Phase = !isOpen
            ? .closed : shownAt.map { .presented(at: $0) } ?? .opening(since: openRequestedAt ?? .now)
        let action = FrostBarIconClick.decide(phase: phase, option: showAlwaysHidden,
                                              showingAlwaysHidden: model.showAlwaysHidden, now: .now)
        switch action {
        case .open(let showAlwaysHidden):
            open(showAlwaysHidden: showAlwaysHidden)
        case .close:
            close(reason: "Menubar Manager icon clicked")
        case .keepOpening(let showAlwaysHidden), .endStalledWait(let showAlwaysHidden):
            if case .endStalledWait = action {
                endStalledOpeningWait()
            } else {
                FrostLog.frostBar.notice("Menubar Manager icon clicked while the Icon Bar is opening; keeping it open")
            }
            guard showAlwaysHidden == true, !model.showAlwaysHidden else { return }
            if shownAt == nil {
                // Not on screen yet: present with the section.
                model.showAlwaysHidden = true
            } else {
                setAlwaysHidden(true)
            }
        case .setAlwaysHidden(let show):
            setAlwaysHidden(show)
        }
    }

    /// The open has waited `FrostBarIconClick.stalledOpening` and the user clicked again. What it waits for that can
    /// be stuck is the previous click forward, waiting for its menu / popover to close: end that forward the way
    /// quitting does (cancelling it closes the presentation it opened and moves the item back), so the panel appears.
    private func endStalledOpeningWait() {
        let waited = openRequestedAt.map { Self.milliseconds(.now - $0) } ?? "?"
        guard let activation = activationTask else {
            FrostLog.frostBar.notice("""
                Menubar Manager icon clicked while the Icon Bar has been opening for \(waited, privacy: .public), waiting for \
                the menu bar to settle; keeping it open
                """)
            return
        }
        FrostLog.frostBar.notice("""
            Menubar Manager icon clicked while the Icon Bar has been opening for \(waited, privacy: .public), waiting for the \
            previous click forward; ending that forward
            """)
        activation.cancel()
    }

    /// Shows / hides the Always Hidden section of the open panel.
    private func setAlwaysHidden(_ show: Bool) {
        sectionTask?.cancel()
        if show {
            model.isAlwaysHiddenFading = false
            withAnimation(FrostBarMetrics.sectionAnimation) { model.showAlwaysHidden = true }
            // Opening the panel loaded the saved pictures of the sections it showed then, without this one.
            if app.permissions.canCaptureImages {
                Task { await app.capturer.preloadCached(requestedItems) }
            }
            return
        }
        // Fade the section out first, then shrink.
        withAnimation(.easeIn(duration: Self.sectionFadeOut)) { model.isAlwaysHiddenFading = true }
        sectionTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.sectionFadeOut)) } catch { return }
            guard let self, self.isOpen else { return }
            withAnimation(FrostBarMetrics.sectionAnimation) { self.model.showAlwaysHidden = false }
            self.model.isAlwaysHiddenFading = false
        }
    }

    private var sectionTask: Task<Void, Never>?
    /// When the current `open` was requested (for the "presented after" log line).
    private var openRequestedAt: ContinuousClock.Instant?
    /// When the panel of the current open went on screen (nil: closed, or still opening).
    private var shownAt: ContinuousClock.Instant?
    /// The Frost icon's predicted right edge (x, the same in CG and AppKit) while it still slides into place after a
    /// lingering item moved back for this open; the panel is anchored there until the slide is over.
    var returnAnchorMaxX: CGFloat?
    private static let sectionFadeOut: TimeInterval = 0.1

    func open(showAlwaysHidden: Bool) {
        guard !isOpen else {
            FrostLog.frostBar.notice("Icon Bar open ignored: it is already open")
            return
        }
        guard !app.presence.isAway else {
            let reasons = app.presence.presence.reasons.map(\.rawValue).sorted().joined(separator: ", ")
            FrostLog.frostBar.notice("Icon Bar open ignored: the user is away (\(reasons, privacy: .public))")
            return
        }
        isOpen = true
        // A previous forward's item may be lingering in the Visible section: move it back now.
        endLingerRequested = true
        hideTask?.cancel()
        sectionTask?.cancel()
        model.showAlwaysHidden = showAlwaysHidden
        model.isAlwaysHiddenFading = false
        model.beginSession()
        #if DEBUG
        openCount += 1
        if let screen = app.sections.iconWindow?.screen ?? NSScreen.main {
            FrameProbe.mark("frostbar-open-\(openCount)", on: screen, duration: .milliseconds(1500))
        }
        #endif
        openRequestedAt = .now
        openTask = Task { [weak self] in
            // The previous click forward hasn't finished (e.g. its menu is still open, or it's moving back); wait for
            // it so the layout is final.
            if let activation = self?.activationTask {
                FrostLog.frostBar.notice("Icon Bar opening: waiting for the click forward in progress")
                await activation.value
            }
            await self?.flushRestoreRetry()
            guard let self, self.isOpen, !Task.isCancelled else { return }
            self.prepareLayout()
            guard self.isOpen, !Task.isCancelled else { return }
            // Load disk-cached captures off the main thread before presenting so tiles show icons on the first frame
            // without keeping SwiftUI glass, Metal, or ScreenCaptureKit warm at launch.
            if self.app.permissions.canCaptureImages { await self.app.capturer.preloadCached(self.requestedItems) }
            guard self.isOpen, !Task.isCancelled else { return }
            #if DEBUG
            FrameProbe.note("cached(images=\(self.app.capturer.images.count))")
            #endif
            self.present()
            if self.returnAnchorMaxX != nil {
                // Presented while the icons still slide after the move back: wait for them to settle, then anchor to
                // the icon's real frame.
                await self.app.sections.waitForSettle()
                self.returnAnchorMaxX = nil
                guard self.isOpen, !Task.isCancelled else { return }
                self.reposition(allowShrink: false)
            }
        }
    }

    /// `reason` is logged (diagnosing an unexpected close on a real Mac needs it).
    func close(animated: Bool = true, reason: StaticString) {
        guard isOpen else { return }
        let shown = shownAt.map { "shown for \(Self.milliseconds(.now - $0))" } ?? "not shown yet"
        FrostLog.frostBar.notice("""
            Icon Bar closed (\(String(describing: reason), privacy: .public)); panel \(shown, privacy: .public)
            """)
        isOpen = false
        shownAt = nil
        returnAnchorMaxX = nil
        openTask?.cancel()
        removeMonitors()
        if isPollingPermissions {
            isPollingPermissions = false
            app.permissions.stopPolling()
        }
        guard let panel, panel.isVisible else {
            model.setActive(false)
            MemoryRelief.releaseUnusedHeap()
            return
        }
        withAnimation(.easeIn(duration: 0.14)) { model.isPresented = false }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            if animated {
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            }
            guard let self, !self.isOpen else { return }
            panel.orderOut(nil)
            self.model.setActive(false)
            MemoryRelief.releaseUnusedHeap()
        }
    }

    /// Refreshes permissions, then rescans.
    private func prepareLayout() {
        app.permissions.refresh()
        app.scanner.rescan()
    }

    private func present() {
        let panel = panel ?? makePanel()
        if !isPollingPermissions {
            isPollingPermissions = true
            app.permissions.startPolling()
        }
        hideTask?.cancel()
        model.setActive(true)
        model.isPresented = false
        reposition()
        panel.makeKeyAndOrderFront(nil)
        shownAt = .now
        #if DEBUG
        FrameProbe.note("ordered")
        #endif
        if let requested = openRequestedAt {
            let key = panel.isKeyWindow ? "key" : "not key"
            FrostLog.frostBar.notice("""
                Icon Bar presented \(Self.milliseconds(.now - requested), privacy: .public) after the \
                click (\(key, privacy: .public))
                """)
        }
        installMonitors()
        presentation += 1
        trackContentSize(presentation)
        // Switch to presented on the next run loop turn so the appearance animation starts from the initial state.
        Task { @MainActor [weak self] in
            guard let self, self.isOpen else { return }
            #if DEBUG
            FrameProbe.note("animate")
            #endif
            withAnimation(.easeOut(duration: 0.18)) { self.model.isPresented = true }
        }
    }

    private func makePanel() -> FrostBarPanel {
        let panel = FrostBarPanel()
        let actions = FrostBarActions(
            activate: { [weak self] item, click in self?.activate(item.windowID, click: click) },
            hover: { [weak self] id in self?.hoveredTile = id },
            refresh: { [weak self] in self?.refresh() },
            grantAccessibility: { [weak self] in
                self?.close(animated: false, reason: "granting Accessibility")
                self?.app.permissions.requestAccessibility()
            },
            openAccessibilitySettings: { [weak self] in
                self?.close(animated: false, reason: "opening System Settings")
                self?.app.permissions.openAccessibilitySettings(
                    usePrivacyOverview: RunningOS.usesSystemProtectionOverride)
            },
            grantScreenRecording: { [weak self] in
                self?.close(animated: false, reason: "granting Screen Recording")
                self?.app.permissions.requestScreenRecording()
            },
            openScreenRecordingSettings: { [weak self] in
                self?.close(animated: false, reason: "opening System Settings")
                self?.app.permissions.openScreenRecordingSettings()
            },
            relaunch: { AppRelauncher.relaunch() },
            openSettings: { [weak self] in
                self?.close(animated: false, reason: "settings opened")
                self?.app.openSettings()
            },
            dismissScreenRecordingHint: { [weak self] in
                withAnimation(.snappy) { self?.app.preferences.screenRecordingHintDismissed = true }
            })
        let hostingView = FrostBarHostingView(rootView: FrostBarView(model: model, actions: actions))
        // Provide only the ideal size; the controller sizes the hosting view and the window (below the Frost icon).
        hostingView.sizingOptions = [.intrinsicContentSize]
        // The content's size changed (called while SwiftUI updates, before the new content is drawn): resize the
        // window right away so frame and content change in the same frame. Never from a later run loop turn: the new
        // content would be drawn into the old frame first.
        hostingView.onIntrinsicSizeChange = { [weak self] in
            guard let self, self.isOpen else { return }
            self.reposition(allowShrink: false)
        }
        panel.contentView = hostingView
        panel.onCancel = { [weak self] in self?.close(reason: "Esc") }
        panel.onSecondaryClick = { [weak self] in
            guard let self, self.isOpen else { return false }
            guard let id = self.hoveredTile, self.model.state.items.contains(where: { $0.windowID == id }) else {
                let hovered = self.hoveredTile.map(String.init) ?? "none"
                FrostLog.frostBar.debug("right click in the Icon Bar but not on a tile (hovered: \(hovered, privacy: .public))")
                return false
            }
            self.activate(id, click: .secondary)
            return true
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
                let key = NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none"
                FrostLog.frostBar.notice("""
                    Icon Bar resigned key (frontmost app \(front, privacy: .public), Menubar Manager key window \
                    \(key, privacy: .public))
                    """)
                guard FrostBarIconClick.closesOnResignKey(shownAt: self.shownAt, now: .now) else {
                    let phase = self.shownAt == nil ? "while still opening" : "right after appearing"
                    FrostLog.frostBar.notice("""
                        keeping the Icon Bar open: it resigned key \(phase, privacy: .public), before the user \
                        could have switched away
                        """)
                    return
                }
                self.close(reason: "panel resigned key")
            }
        })
        self.panel = panel
        self.hostingView = hostingView
        return panel
    }

    // MARK: - Positioning

    /// Places the panel by its content size: right edge aligned with the Frost icon's right edge, dropping down (at
    /// least 8 pt from the visible area's sides), top edge 6 pt below the menu bar. The panel follows the system
    /// appearance; monochrome glyphs are tinted for the glass's actual brightness (see `FrostBarState.templates`).
    ///
    /// Size changes while the panel is visible (`allowShrink == false`, called synchronously when SwiftUI reports a new
    /// content size, before drawing it): growing is applied at once, with implicit animations disabled, so the window
    /// frame and the content change in the same frame. Shrinking waits until the content has finished animating
    /// (`shrinkDelay`): the content is pinned to the window's top-trailing corner (`TopTrailingPin`), so the leftover
    /// margin is invisible, and a section that fades out keeps its room until it's gone.
    ///
    /// Multiple displays: the icon window is the real window, always on the display with the active menu bar. Clicking
    /// the snowflake on a screen makes that screen's menu bar active (the real window has already moved there before
    /// the click is handled; if the click never reaches the button, `SectionController` replays it, see
    /// `ReplicaClickDetector`). So the panel opens below the clicked screen's snowflake, and forwarded menus open on
    /// that screen too.
    private func reposition(allowShrink: Bool = true) {
        guard let panel, let hostingView else { return }
        let iconWindow = app.sections.iconWindow
        guard let screen = iconWindow?.screen ?? NSScreen.screens.first else { return }
        let iconFrame = iconWindow?.frame
        let menuBarHeight = PanelPlacement.menuBarHeight(screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
                                                         fallback: iconFrame?.height ?? 24)
        let maxWidth = PanelPlacement.maxContentWidth(visibleFrame: screen.visibleFrame)
        let maxHeight = PanelPlacement.maxContentHeight(screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
                                                        menuBarHeight: menuBarHeight)
        if model.maxWidth != maxWidth { model.maxWidth = maxWidth }
        if model.maxHeight != maxHeight { model.maxHeight = maxHeight }
        let content = Self.contentSize(of: hostingView)
        var size = content
        if allowShrink {
            shrinkTask?.cancel()
            shrinkTask = nil
        } else if panel.isVisible {
            size = CGSize(width: max(size.width, panel.frame.width), height: max(size.height, panel.frame.height))
            if size != content { scheduleShrink() }
        }
        let frame = PanelPlacement.frame(size: size, inset: FrostBarMetrics.inset, topInset: FrostBarMetrics.topInset,
                                         anchorMaxX: returnAnchorMaxX ?? iconFrame?.maxX ?? screen.visibleFrame.maxX,
                                         screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
                                         menuBarHeight: menuBarHeight)
        guard panel.frame != frame else { return }
        #if DEBUG
        if panel.isVisible { FrameProbe.note("resize(\(Int(panel.frame.width))x\(Int(panel.frame.height))->\(Int(frame.width))x\(Int(frame.height)))") }
        #endif
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            // The resize can happen inside an animated SwiftUI update (⌥-click shows the Always Hidden section): keep
            // the window's new bounds out of that animation.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { panel.setFrame(frame, display: false) }
        }
        CATransaction.commit()
    }

    /// The SwiftUI content's size (its ideal size).
    private static func contentSize(of hostingView: NSView) -> CGSize {
        let size = hostingView.intrinsicContentSize
        guard size.width != NSView.noIntrinsicMetric, size.height != NSView.noIntrinsicMetric else {
            return hostingView.fittingSize
        }
        return size
    }

    /// Shrinks the window to the content once the content has stopped changing (see `reposition`).
    private func scheduleShrink() {
        shrinkTask?.cancel()
        shrinkTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.shrinkDelay) } catch { return }
            guard let self, self.isOpen else { return }
            self.shrinkTask = nil
            self.reposition(allowShrink: true)
        }
    }

    private var shrinkTask: Task<Void, Never>?
    /// Longer than the content's own animations (`FrostBarMetrics.sectionAnimation`, the appearance animation).
    private static let shrinkDelay: Duration = .milliseconds(400)

    /// Repositions when the content (icons, screenshots, state) changes, even if the size doesn't (e.g. only the ⌥
    /// state or a screenshot changed; also catches a screen change). Size changes themselves are applied right away
    /// through `FrostBarHostingView.onIntrinsicSizeChange`.
    private func trackContentSize(_ presentation: Int) {
        withObservationTracking {
            _ = model.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isOpen, self.presentation == presentation else { return }
                self.reposition(allowShrink: false)
                self.trackContentSize(presentation)
            }
        }
    }

    // MARK: - Close on outside click

    private func installMonitors() {
        removeMonitors()
        monitors.add(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            // Clicks in other apps (not Frost's own synthetic events: a new item placed meanwhile, see
            // `NewItemPlacer`).
            global: { [weak self] event in
                guard !SyntheticEvents.isPostedByFrost(event) else {
                    FrostLog.frostBar.debug("ignoring Menubar Manager's own synthetic mouse event")
                    return
                }
                // On macOS 27 the system owns the menu bar, so even the snowflake's mouse-down reaches the
                // global monitor. Leave a plain left click to its action, as the local monitor does on 26;
                // closing here would make the subsequent mouse-up open the panel again.
                if let self, self.app.backend == .accessibility, event.type == .leftMouseDown,
                   !event.modifierFlags.contains(.control),
                   self.frostIconFrames.contains(where: { $0.contains(event.screenLocation) }) {
                    return
                }
                self?.close(reason: "click outside (other app)")
            },
            // Clicks in Frost's own windows (settings, onboarding, status items).
            local: { [weak self] event in self?.handleLocalMouseDown(event) })
    }

    private func handleLocalMouseDown(_ event: NSEvent) {
        guard isOpen, event.window !== panel, !SyntheticEvents.isPostedByFrost(event) else { return }
        // A left click on the Frost icon is handled by `toggle` (close or switch ⌥); closing here first would make
        // it reopen immediately.
        if event.window === app.sections.iconWindow, event.type == .leftMouseDown,
           !event.modifierFlags.contains(.control) {
            return
        }
        close(reason: "click outside (Menubar Manager window)")
    }

    private func removeMonitors() {
        monitors.removeAll()
    }

    // MARK: - Shown items

    /// Items the panel shows: the Hidden section (plus the Always Hidden section with ⌥).
    private var requestedItems: [MenuBarItem] {
        let layout = model.layout
        return layout[.hidden, default: []] + (model.showAlwaysHidden ? layout[.alwaysHidden, default: []] : [])
    }

    /// The Frost icon's frame on each display (AppKit coordinates): the real window (on the active menu bar) plus
    /// replicas on other displays.
    private var frostIconFrames: [CGRect] {
        let replicas = app.scanner.replicaIconFrames.values.map(ScreenCoordinates.appKitRect(fromCG:))
        return (app.sections.iconWindow.map { [$0.frame] } ?? []) + replicas
    }

    /// Reads the menu bar again (the Refresh button of an unreadable menu bar).
    private func refresh() {
        guard refreshTask == nil else { return }
        model.isRefreshing = true
        refreshTask = Task { [weak self] in
            guard let self else { return }
            self.app.permissions.refresh()
            await self.app.scanner.refreshOwnership()
            // Let the refresh animation complete at least one full turn.
            try? await Task.sleep(for: .milliseconds(500))
            self.model.isRefreshing = false
            self.refreshTask = nil
        }
    }

    /// For log lines.
    private static func milliseconds(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return String(format: "%.0f ms", Double(seconds) * 1000 + Double(attoseconds) / 1e15)
    }
}
