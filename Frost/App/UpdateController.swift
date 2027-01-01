import AppKit
import FrostCore
import Observation
import Sparkle

/// Sparkle automatic updates (`SPUStandardUpdaterController`). Only a release build updates itself: `scripts/release.sh`
/// has the feed URL and the public key written into Info.plist (`SUFeedURL` / `SUPublicEDKey`), and a build without
/// them has no updater at all (`AppUpdates.hasFeed`). Sparkle persists the settings in UserDefaults.
///
/// An update is downloaded in the background and installed as soon as the app is idle (`activity`): a menu bar app
/// stays open for weeks, so waiting for it to quit would leave it out of date.
///
/// Gentle reminders (https://sparkle-project.org/documentation/gentle-reminders): Frost is an accessory app (no Dock
/// icon, no menu bar menus), so an update window Sparkle opens behind other apps' windows after a scheduled check could
/// go unnoticed indefinitely. When Sparkle would show a scheduled update in immediate focus (e.g. shortly after
/// launch) it does so itself; otherwise Frost records it in `pendingUpdateVersion` instead, which shows a badge on the
/// Frost icon and an "Update Available…" item in its menu; choosing it calls `checkForUpdates()`, which brings the
/// update window to the front. The reminder ends when the user attends to the update or the update session ends.
///
/// Modal alerts (e.g. "Update Error!" when a user-initiated check fails; Sparkle never shows errors of scheduled
/// background checks) run an app-modal session that blocks every other Frost window, the Frost icon included. Frost
/// brings the alert to the front when it appears and whenever the user clicks the Frost icon while it is up, so the
/// click is never simply dead and the alert can't hide behind other apps' windows.
///
/// For testing, `defaults write dev.lubelski.menubar-manager SUFeedURL <url>` points it at a local feed (user defaults take
/// precedence over Info.plist).
@Observable
@MainActor
final class UpdateController {
    /// Whether this build can update itself.
    let isAvailable: Bool
    /// What the app is doing now, to decide whether it may relaunch into an update. Set by AppDelegate.
    @ObservationIgnored var activity: () -> AppUpdates.Activity = { .init() }

    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    @ObservationIgnored private let updaterDelegate = UpdaterDelegate()
    @ObservationIgnored private let userDriverDelegate = UserDriverDelegate()
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastCheckObservation: NSKeyValueObservation?

    /// Whether a check can start now (false while checking, downloading or installing). Enables "Check for Updates...".
    private(set) var canCheckForUpdates = false

    /// When the last check ended (scheduled or user-initiated); nil if Frost never checked. Sparkle keeps it in user
    /// defaults and updates it after every check.
    private(set) var lastUpdateCheckDate: Date?

    /// The version of an update found by a scheduled check that is waiting for the user's attention (gentle
    /// reminder); nil when there is none.
    private(set) var pendingUpdateVersion: String?

    /// Whether to look for, download and install updates without asking.
    var updatesAutomatically = false {
        didSet {
            guard let updater = controller?.updater, updatesAutomatically != oldValue else { return }
            updater.automaticallyChecksForUpdates = updatesAutomatically
            updater.automaticallyDownloadsUpdates = updatesAutomatically
            // An update that is already waiting is not relaunched into after this is turned off. Sparkle still
            // installs it when the app quits.
            if updatesAutomatically { installWhenIdle() } else { pendingInstall?.cancel() }
        }
    }

    init(info: [String: Any]? = Bundle.main.infoDictionary) {
        isAvailable = AppUpdates.hasFeed(info)
        guard isAvailable else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: updaterDelegate,
                                                      userDriverDelegate: userDriverDelegate)
        self.controller = controller
        updaterDelegate.onReadyToInstall = { [weak self] install in
            self?.readyInstall = install
            self?.installWhenIdle()
        }
        updatesAutomatically = controller.updater.automaticallyChecksForUpdates
            && controller.updater.automaticallyDownloadsUpdates
        canCheckForUpdates = controller.updater.canCheckForUpdates
        canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, change in
            let value = change.newValue ?? false
            MainActor.assumeIsolated { self?.canCheckForUpdates = value }
        }
        lastUpdateCheckDate = controller.updater.lastUpdateCheckDate
        lastCheckObservation = controller.updater.observe(\.lastUpdateCheckDate, options: [.new]) { [weak self] _, change in
            let value = change.newValue ?? nil
            MainActor.assumeIsolated { self?.lastUpdateCheckDate = value }
        }
        userDriverDelegate.onReminder = { [weak self] version in
            FrostLog.app.notice("update \(version, privacy: .public) available (scheduled check); showing a reminder")
            self?.pendingUpdateVersion = version
        }
        userDriverDelegate.onReminderEnded = { [weak self] in
            guard let self, self.pendingUpdateVersion != nil else { return }
            self.pendingUpdateVersion = nil
        }
        userDriverDelegate.onModalAlert = { [weak self] shown in self?.modalAlertChanged(shown) }
    }

    @ObservationIgnored private var pendingInstall: Task<Void, Never>?
    /// Installs the update that is downloaded and ready, and relaunches.
    @ObservationIgnored private var readyInstall: (() -> Void)?

    /// Installs and relaunches once nothing would be cut off. If the app quits first, Sparkle installs the update then.
    private func installWhenIdle() {
        pendingInstall?.cancel()
        guard updatesAutomatically, let install = readyInstall else { return }
        pendingInstall = Task { [weak self] in
            while let self, !AppUpdates.mayRelaunch(self.activity()) {
                do { try await Task.sleep(for: Self.idlePoll) } catch { return }
            }
            guard !Task.isCancelled else { return }
            FrostLog.app.notice("installing an update and relaunching")
            install()
        }
    }

    private static let idlePoll: Duration = .seconds(30)

    @ObservationIgnored private var modalAlertMonitor: Any?

    private func modalAlertChanged(_ shown: Bool) {
        if let modalAlertMonitor {
            NSEvent.removeMonitor(modalAlertMonitor)
            self.modalAlertMonitor = nil
        }
        guard shown else { return }
        FrostLog.app.notice("Sparkle is showing a modal alert")
        NSApp.activate()
        // Clicks on the Frost icon can't do anything while the alert's modal session runs: bring the alert forward.
        // Local monitors still see events of a modal session (they run before dispatch).
        modalAlertMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated {
                guard let alert = NSApp.modalWindow, event.window !== alert,
                      event.window?.className.contains("StatusBar") == true else { return }
                FrostLog.app.notice("Menubar Manager icon clicked while a Sparkle alert is up; bringing the alert to the front")
                NSApp.activate()
                alert.makeKeyAndOrderFront(nil)
            }
            return event
        }
    }

    /// User-initiated check: shows Sparkle's update window if an update exists, otherwise reports that Frost is up to
    /// date. With a pending reminder, brings that update's window to the front.
    func checkForUpdates() {
        FrostLog.app.notice("user-initiated update check")
        controller?.checkForUpdates(nil)
    }
}

/// Hands an update that is downloaded and ready to `UpdateController`, instead of leaving it for when the app quits.
/// Sparkle calls it on the main thread.
@MainActor
private final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    var onReadyToInstall: ((@escaping () -> Void) -> Void)?

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        nonisolated(unsafe) let install = immediateInstallHandler
        MainActor.assumeIsolated { self.onReadyToInstall?(install) }
        return true
    }
}

/// Sparkle's standard user driver delegate: opts in to gentle reminders and reports them to `UpdateController`.
/// Sparkle calls it on the main thread.
@MainActor
private final class UserDriverDelegate: NSObject, SPUStandardUserDriverDelegate {
    /// A scheduled check found an update that Frost shows a reminder for (argument: its display version).
    var onReminder: ((String) -> Void)?
    /// The user attended to the update, or the update session ended.
    var onReminderEnded: (() -> Void)?
    /// A modal alert is about to be shown (true) / was dismissed (false).
    var onModalAlert: ((Bool) -> Void)?

    nonisolated func standardUserDriverWillShowModalAlert() {
        MainActor.assumeIsolated { self.onModalAlert?(true) }
    }

    nonisolated func standardUserDriverDidShowModalAlert() {
        MainActor.assumeIsolated { self.onModalAlert?(false) }
    }

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Let Sparkle show a scheduled update only when it would do so in immediate focus; otherwise Frost shows a
    /// reminder (see `UpdateController`).
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                                          andInImmediateFocus immediateFocus: Bool)
        -> Bool {
        immediateFocus
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                               forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {
        guard !handleShowingUpdate else { return }
        let version = update.displayVersionString
        MainActor.assumeIsolated { self.onReminder?(version) }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { self.onReminderEnded?() }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { self.onReminderEnded?() }
    }
}
