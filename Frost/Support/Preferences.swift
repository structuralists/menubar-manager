import AppKit
import FrostCore
import Observation

/// User preferences. Read at init; every property writes back to `UserDefaults.standard` when it changes.
@Observable
@MainActor
final class Preferences {
    private enum Key {
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let keepItemSections = "keepItemSections"
        static let screenRecordingHintDismissed = "screenRecordingHintDismissed"
    }

    @ObservationIgnored private let defaults: UserDefaults

    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Key.hasCompletedOnboarding) }
    }

    /// Move an icon back into the section the user keeps it in when its app relaunches and the system re-adds it
    /// elsewhere (`SectionKeeper`).
    var keepItemSections: Bool {
        didSet { defaults.set(keepItemSections, forKey: Key.keepItemSections) }
    }

    /// The user closed the "Grant Screen Recording to see real icons" hint (Frost Bar and layout editor).
    var screenRecordingHintDismissed: Bool {
        didSet { defaults.set(screenRecordingHintDismissed, forKey: Key.screenRecordingHintDismissed) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hasCompletedOnboarding = defaults.object(forKey: Key.hasCompletedOnboarding) as? Bool ?? false
        keepItemSections = defaults.object(forKey: Key.keepItemSections) as? Bool ?? true
        screenRecordingHintDismissed = defaults.bool(forKey: Key.screenRecordingHintDismissed)
    }

    /// Whether to show the "Grant Screen Recording to see real icons" hint. Never on a macOS where Frost doesn't
    /// capture: asking for the permission there would promise images Frost cannot produce.
    func showsScreenRecordingHint(_ capabilities: PermissionCapabilities) -> Bool {
        RunningOS.usesScreenRecording && capabilities.suggestsScreenRecording && !screenRecordingHintDismissed
    }
}
