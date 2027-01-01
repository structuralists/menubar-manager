import Testing
@testable import FrostCore

@Suite struct AppUpdatesTests {
    @Test func onlyABuildWithAFeedAndAKeyUpdates() {
        #expect(AppUpdates.hasFeed(["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": "key"]))
        #expect(!AppUpdates.hasFeed(nil))
        #expect(!AppUpdates.hasFeed([:]))
        #expect(!AppUpdates.hasFeed(["SUFeedURL": "https://example.com/appcast.xml"]))
        #expect(!AppUpdates.hasFeed(["SUFeedURL": "", "SUPublicEDKey": "key"]))
        #expect(!AppUpdates.hasFeed(["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": ""]))
    }

    @Test func anUpdateWaitsWhileTheAppIsInUse() {
        #expect(AppUpdates.mayRelaunch(.init()))
        #expect(!AppUpdates.mayRelaunch(.init(isMovingIcons: true)))
        #expect(!AppUpdates.mayRelaunch(.init(isBarOpen: true)))
        #expect(!AppUpdates.mayRelaunch(.init(isWindowOpen: true)))
    }
}
