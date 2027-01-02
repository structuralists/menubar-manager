import Testing
@testable import FrostCore

/// Which menu bar items the system owns (`SystemItemRules`): they are never moved, hidden or dragged.
@Suite struct SystemItemRulesTests {
    /// Control Center's clock and Control Center button, recognized by their AX identifiers.
    @Test func controlCentersOwnItemsAreFixed() {
        #expect(SystemItemRules.isFixed(bundleID: SystemItemRules.controlCenterBundleID,
                                        axIdentifier: SystemItemRules.clockIdentifier))
        #expect(SystemItemRules.isFixed(bundleID: SystemItemRules.controlCenterBundleID,
                                        axIdentifier: SystemItemRules.controlCenterIdentifier))
        // A Control Center module (not the clock or the button) is movable: it has its own identifier.
        #expect(!SystemItemRules.isFixed(bundleID: SystemItemRules.controlCenterBundleID,
                                         axIdentifier: "com.apple.menuextra.battery"))
    }

    /// The bar's own process owns the clock, the Control Center button **and** the overflow chevron, none
    /// of which describe themselves. Matching on the owner is what tells them
    /// apart — without it the chevron was treated as one of the user's icons and offered as a drop target, and a drop
    /// then failed because the chevron disappears as soon as the bar stops overflowing.
    @Test func everythingMenuBarAgentOwnsIsFixed() {
        #expect(SystemItemRules.isFixed(bundleID: SystemItemRules.menuBarAgentBundleID, axIdentifier: nil))
        #expect(SystemItemRules.isFixed(bundleID: SystemItemRules.menuBarAgentBundleID, axIdentifier: nil))
        #expect(SystemItemRules.isFixed(bundleID: SystemItemRules.menuBarAgentBundleID,
                                        axIdentifier: "com.apple.menuextra.clock"))
    }

    /// A third-party item is movable, also when it looks like a system one.
    @Test func thirdPartyItemsAreMovable() {
        #expect(!SystemItemRules.isFixed(bundleID: "com.example.app", axIdentifier: nil))
        #expect(!SystemItemRules.isFixed(bundleID: "com.example.app", axIdentifier: SystemItemRules.clockIdentifier))
    }
}
