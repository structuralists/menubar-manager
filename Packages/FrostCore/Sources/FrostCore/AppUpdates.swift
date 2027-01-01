import Foundation

/// The rules for updating the app, kept apart from Sparkle so they can be tested.
///
/// Only a release build updates itself: `scripts/release.sh` has `scripts/bundle.sh` write the feed address and the
/// public signing key into Info.plist. A build without them has no updater, so a development copy is never replaced.
public enum AppUpdates {
    /// Whether a bundle with this Info.plist has a feed to update from.
    public static func hasFeed(_ info: [String: Any]?) -> Bool {
        guard let feed = info?["SUFeedURL"] as? String, let key = info?["SUPublicEDKey"] as? String else {
            return false
        }
        return !feed.isEmpty && !key.isEmpty
    }

    /// What the app is doing that a relaunch would cut off.
    public struct Activity: Equatable, Sendable {
        /// An icon is being moved, or is out of its place until its menu closes.
        public var isMovingIcons: Bool
        /// The bar with the hidden icons is open.
        public var isBarOpen: Bool
        /// The settings or the welcome window is open.
        public var isWindowOpen: Bool

        public init(isMovingIcons: Bool = false, isBarOpen: Bool = false, isWindowOpen: Bool = false) {
            self.isMovingIcons = isMovingIcons
            self.isBarOpen = isBarOpen
            self.isWindowOpen = isWindowOpen
        }
    }

    /// Whether the app may quit and relaunch into an update now.
    public static func mayRelaunch(_ activity: Activity) -> Bool {
        activity == Activity()
    }
}
