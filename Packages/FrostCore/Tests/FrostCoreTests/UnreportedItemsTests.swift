import CoreGraphics
import Testing
@testable import FrostCore

struct UnreportedItemsTests {
    private let star = ItemIdentity(bundleID: "com.example.app", key: "desc:Star")

    private func item(pid: pid_t = 100, width: CGFloat = 34) -> MenuBarItem {
        MenuBarItem(windowID: AXMenuBarInventory.windowID(bundleID: star.bundleID, identityKey: star.key, pid: pid),
                    frame: CGRect(x: 500, y: 0, width: width, height: 24), isOnScreen: true, windowTitle: "Star",
                    bundleID: star.bundleID, pid: pid, axDescription: "Star", identityKey: star.key)
    }

    @Test func listsAHiddenIconTheBarDoesNotReport() throws {
        var unreported = UnreportedItems()
        let found = unreported.items(sections: [star: .hidden], reported: [], running: [star.bundleID: 100])
        let only = try #require(found.first)
        #expect(found.count == 1)
        #expect(only.identity == star)
        #expect(only.axDescription == "Star")
        #expect(!only.isReported && !only.isOnScreen)
    }

    /// The same ID as when it was reported: the tile and the picture stay with the icon.
    @Test func keepsTheIDAndSizeItWasReportedWith() {
        var unreported = UnreportedItems()
        unreported.observe([item()])
        let found = unreported.items(sections: [star: .hidden], reported: [], running: [star.bundleID: 100])
        #expect(found.map(\.windowID) == [item().windowID])
        #expect(found.first?.frame.width == 34)
    }

    @Test func getsTheNewProcessAfterItsAppRestarts() {
        var unreported = UnreportedItems()
        unreported.observe([item(pid: 100)])
        let found = unreported.items(sections: [star: .hidden], reported: [], running: [star.bundleID: 200])
        #expect(found.map(\.windowID) == [item(pid: 200).windowID])
        #expect(found.first?.pid == 200)
    }

    @Test func leavesOutReportedVisibleAndQuit() {
        var unreported = UnreportedItems()
        let running = [star.bundleID: pid_t(100)]
        #expect(unreported.items(sections: [star: .hidden], reported: [item()], running: running).isEmpty)
        #expect(unreported.items(sections: [star: .visible], reported: [], running: running).isEmpty)
        #expect(unreported.items(sections: [star: .hidden], reported: [], running: [:]).isEmpty)
    }

    @Test func leavesOutAnIconThatStaysMissingWhileEverythingIsDrawn() {
        var unreported = UnreportedItems()
        let running = [star.bundleID: pid_t(100)]
        #expect(unreported.items(sections: [star: .hidden], reported: [], running: running, isEverythingDrawn: true).isEmpty)
        #expect(unreported.items(sections: [star: .hidden], reported: [], running: running).isEmpty)
        unreported.observe([item()])
        #expect(unreported.items(sections: [star: .hidden], reported: [], running: running).count == 1)
    }

    @Test func readsTheTextOutOfAKey() {
        #expect(ItemIdentityKey.text(of: "desc:Status\\#0") == "Status#0")
        #expect(ItemIdentityKey.text(of: "help:Weather#1") == "Weather")
        #expect(ItemIdentityKey.text(of: "idx:0") == nil)
    }
}
