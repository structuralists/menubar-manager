import AppKit
import Observation

public enum ScanStatus: Equatable, Sendable {
    case notScanned
    case ok
    /// Accessibility reported no other app's menu bar item — tell the user explicitly instead of silently showing an
    /// empty list.
    case noWindows
}

/// Menu bar geometry of one display (CG global coordinates, top-left origin).
public struct MenuBarDisplay: Hashable, Sendable {
    public var id: CGDirectDisplayID
    public var frame: CGRect

    public init(id: CGDirectDisplayID, frame: CGRect) {
        self.id = id
        self.frame = frame
    }
}

/// Lists the menu bar's items, read from Accessibility (`AXMenuBarInventory`): when asked, when apps launch or quit, and
/// every `watchInterval`. A read takes about 300 ms (each hung app uses up the full 0.25 s timeout) and runs in the
/// background, never blocking the main thread.
@MainActor
@Observable
public final class MenuBarItemScanner {
    public private(set) var items: [MenuBarItem] = []
    public private(set) var status: ScanStatus = .notScanned
    /// The display `items` are on: the one with the active menu bar, where the Frost icon's real window is.
    /// nil until the first scan.
    public private(set) var menuBarDisplay: MenuBarDisplay?
    /// CG frame of the Frost icon's real window (injected by the app layer, converted from `button.window.frame`): it
    /// decides which display has the active menu bar.
    @ObservationIgnored public var iconFrame: () -> CGRect? = { nil }

    /// Frost's own status items with their current frames (an Accessibility read skips this process). Injected by the
    /// app layer.
    @ObservationIgnored public var ownItems: () -> [AXMenuBarInventory.OwnItem] = { [] }

    /// What the order table says about icons without names. Injected by the app layer.
    @ObservationIgnored public var orderTableKeys: () -> OrderTableKeys? = { nil }

    /// Whether every icon the bar has is drawn, so that one missing from a read is gone. Injected by the app layer.
    @ObservationIgnored public var isEverythingDrawn: () -> Bool = { false }

    /// Called after every Accessibility read, whether or not `items` changed.
    @ObservationIgnored public var didRead: () -> Void = {}

    @ObservationIgnored private var runningAppsObservation: NSKeyValueObservation?
    @ObservationIgnored private var pendingRescan: Task<Void, Never>?
    /// How often the items are read again when nothing else triggers a scan: they can appear and disappear (an item
    /// blinking for unread messages) without anything to notice, so a slow poll keeps the list honest without loading
    /// the machine.
    public static let watchInterval: Duration = .seconds(3)
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var axReadInFlight = false
    @ObservationIgnored private var axReadPending = false
    #if DEBUG
    /// The item list the last log line described (Debug builds log it whenever it changes).
    @ObservationIgnored private var lastAccessibilitySummary = ""
    #endif

    public init() {}

    public func start() {
        // Rescan when apps launch / quit. Uses KVO on `runningApplications` rather than the didLaunch /
        // didTerminate notifications: the system does not post those for LSUIElement (accessory) apps, and most
        // menu bar apps are LSUIElement (verified in the VM).
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.scheduleRescan()
            }
        }
        rescan()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: Self.watchInterval) } catch { return }
                guard let self else { return }
                self.rescan()
            }
        }
    }

    /// Coalesces bursts of triggers: status items often appear a little after an app launches, so scan after 1 second.
    public func scheduleRescan(after delay: Duration = .seconds(1)) {
        pendingRescan?.cancel()
        pendingRescan = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.rescan()
        }
    }

    /// Starts an AX read unless one is running; a request that arrives meanwhile is remembered and served by a
    /// follow-up read, so a caller that just changed something (a divider width, a move) sees the result. `items`
    /// are published when the read returns.
    public func rescan() {
        guard !axReadInFlight else {
            axReadPending = true
            return
        }
        axReadInFlight = true
        Task { [weak self] in
            await self?.performAccessibilityRead()
            await self?.finishAccessibilityRead()
        }
    }

    /// An AX read the caller waits for. A read already in flight started before whatever the caller changed, so it
    /// is waited out and one more read — the caller's — is made afterwards; the caller is woken by that read rather
    /// than by polling for a moment with no read running. Polling for a gap looks fine and isn't: the three-second
    /// watch starts the next read in the same turn the previous one ends, so a caller waiting for an idle moment can
    /// wait forever while reads keep completing. Everyone waiting is woken together, by the one extra read.
    public func refreshItems() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            axReadWaiters.append(continuation)
            if axReadInFlight { axReadPending = true } else { rescan() }
        }
    }

    /// Callers waiting for a fresh read (`refreshItems`); woken by the read that serves them.
    @ObservationIgnored private var axReadWaiters: [CheckedContinuation<Void, Never>] = []

    /// Finishes a read (the read itself has already happened): if anyone is waiting, one more read is made and they
    /// are woken — the caller's own read, which starts after whatever it changed; otherwise a read someone asked for
    /// meanwhile is started.
    private func finishAccessibilityRead() async {
        guard !axReadWaiters.isEmpty else {
            axReadInFlight = false
            if axReadPending {
                axReadPending = false
                rescan()
            }
            return
        }
        // A caller is waiting: read once more, while still marked in flight so no other read starts meanwhile, and
        // wake exactly those who were waiting when it started. A caller that arrives *during* it wants geometry from
        // after its own change, so it waits for a read of its own rather than being handed this one's older result.
        axReadPending = false
        let waiting = axReadWaiters
        axReadWaiters = []
        await performAccessibilityRead()
        axReadInFlight = false
        for waiter in waiting { waiter.resume() }
        // A watch tick, or a caller that arrived during that read, still gets its own.
        if axReadPending || !axReadWaiters.isEmpty {
            axReadPending = false
            rescan()
        }
    }

    private func performAccessibilityRead() async {
        let axItems = await AXExtrasReader.readAllInBackground(isComplete: isEverythingDrawn(), order: orderTableKeys())
        let displays = Self.currentDisplays()
        let iconFrame = iconFrame()
        let display = iconFrame.flatMap { frame in
            displays.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
        } ?? displays.first { $0.id == CGMainDisplayID() } ?? displays.first
        if let display, menuBarDisplay != display {
            menuBarDisplay = display
            let frame = NSStringFromRect(display.frame)
            FrostLog.scanner.notice("""
                managing the menu bar of display \(display.id) \(frame, privacy: .public) \
                (main display \(CGMainDisplayID()))
                """)
        }
        let bounds = display?.frame ?? CGDisplayBounds(CGMainDisplayID())
        let scan = AXMenuBarInventory.scan(axItems: axItems, own: ownItems(), displayBounds: bounds)
        // `scan.windows` always includes Frost's own items, so empty `axItems` (e.g. restricted
        // System & App Protection Override on 27.3+) must report `.noWindows` rather than `.ok` with 0 icons.
        publish(scan)
        didRead()
        #if DEBUG
        // The item list is what every later decision is based on, and it exists only here; log it when it changes.
        // IDs and geometry only: a title is the item's AX description, which may be user content
        // (`AGENTS.md`, logging: item titles are private).
        let summary = scan.windows.map { "\($0.windowID)@\(Int($0.frame.minX))/w\(Int($0.frame.width))" }
            .joined(separator: " ")
        if summary != lastAccessibilitySummary {
            lastAccessibilitySummary = summary
            FrostLog.scanner.notice("bar: \(summary, privacy: .public)")
        }
        #endif
    }

    /// `items` and `status` are only assigned when they change: every assignment notifies observers (the layout editor
    /// and the Frost Bar redraw), and most reads find the menu bar as it was.
    private func publish(_ scan: AXMenuBarInventory.Scan) {
        let fresh = scan.windows.map { window in
            let owner = scan.ownership[window.windowID]
            return MenuBarItem(windowID: window.windowID, frame: window.frame, isOnScreen: window.isOnScreen,
                               windowTitle: window.title, bundleID: owner?.bundleID, pid: owner?.pid,
                               axDescription: owner?.description, axTitle: owner?.title,
                               axIdentifier: owner?.identifier, identityKey: owner?.identityKey)
        }
        if fresh != items { items = fresh }
        if scan.scanStatus != status { status = scan.scanStatus }
    }

    private static func currentDisplays() -> [MenuBarDisplay] {
        NSScreen.screens.compactMap { screen in
            screen.displayID.map { MenuBarDisplay(id: $0, frame: CGDisplayBounds($0)) }
        }
    }
}
