import CoreGraphics

/// Recognizes the status items macOS doesn't let anyone move: everything `MenuBarAgent` owns, and Control Center's clock
/// and Control Center button by their AX identifiers (other Control Center modules are movable).
///
/// Items of any other owner are always movable (a third-party "Clock" is just a clock).
public enum SystemItemRules {
    public static let controlCenterBundleID = "com.apple.controlcenter"
    public static let clockIdentifier = "com.apple.menuextra.clock"
    public static let controlCenterIdentifier = "com.apple.menuextra.controlcenter"
    /// `MenuBarAgent` draws the whole bar and reports the extras it owns itself: the clock, the Control
    /// Center button and the overflow chevron, none of which can be moved or hidden by anyone else.
    public static let menuBarAgentBundleID = "com.apple.MenuBarAgent"
    static let fixedIdentifiers: Set<String> = [clockIdentifier, controlCenterIdentifier]

    /// Whether an item with these attributes is fixed by the system.
    public static func isFixed(bundleID: String?, axIdentifier: String?) -> Bool {
        if bundleID == menuBarAgentBundleID { return true }
        return bundleID == controlCenterBundleID && fixedIdentifiers.contains(axIdentifier ?? "")
    }

    /// Whether the item is macOS's overflow chevron.
    ///
    /// The bar's own process owns it, and — unlike the clock and the Control Center button, which have neither an
    /// identifier, a description nor a title — it describes itself ("Show Hidden Menu Bar Items"). That is what tells
    /// the three apart: the chevron sits at the *left* end of the trailing area, so treating it as one of the
    /// trailing system items would put Frost's snowflake at the far left instead of next to Control Center.
    public static func isOverflowChevron(bundleID: String?, axDescription: String?) -> Bool {
        bundleID == menuBarAgentBundleID && !(axDescription ?? "").isEmpty
    }
}
