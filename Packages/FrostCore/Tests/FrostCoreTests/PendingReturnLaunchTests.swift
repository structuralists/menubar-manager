import Testing
import CoreGraphics
import Foundation
@testable import FrostCore

/// Icons that were moved out for a click when the app quit: what the next launch reads back from `UserDefaults`
/// (`ItemMemoryStore`), and where it moves them.
@MainActor
@Suite struct PendingReturnLaunchTests {
    let suiteName = "PendingReturnLaunchTests-\(UUID().uuidString)"
    let defaults: UserDefaults
    let controls = FrostControlWindows(icon: 100, hiddenSeparator: 101, alwaysHiddenSeparator: 102)

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    /// The record stays while the icon is in the right section but the wrong slot, and goes once it was seen back.
    @Test func theRecordStaysUntilTheExactSlotIsObserved() throws {
        defer { cleanUp() }
        let stored = """
            [{"bundleID":"com.example.B","key":"desc:B","section":"hidden",\
            "right":{"bundleID":"com.example.C","key":"desc:C"},\
            "left":{"bundleID":"com.example.A","key":"desc:A"}}]
            """
        defaults.set(Data(stored.utf8), forKey: "pendingItemReturns.v1")
        let first = ItemMemoryStore(defaults: defaults)
        let record = try #require(first.keeper.pendingReturns[id("B")])
        let a = item(1, "A"), b = item(2, "B"), c = item(3, "C")
        let wrong: MenuBarLayout = [.hidden: [a, c, b]]
        let plan = record.restorePlan(for: 2, in: wrong, controls: controls)
        #expect(plan.destination(in: wrong) == .leftOf(3))
        #expect(!plan.isInPlace(in: wrong))
        // No completion call on rejection/failure: a second launch still has the same return.
        let second = ItemMemoryStore(defaults: defaults)
        #expect(second.keeper.pendingReturns[id("B")] == record)
        #expect(plan.isInPlace(in: [.hidden: [a, b, c]]))
        second.completeVerifiedReturn(id("B"))
        #expect(ItemMemoryStore(defaults: defaults).keeper.pendingReturns.isEmpty)
        #expect(defaults.data(forKey: "pendingItemReturns.v1") == nil)
    }

    func item(_ windowID: CGWindowID, _ name: String) -> MenuBarItem {
        MenuBarItem(windowID: windowID, frame: CGRect(x: CGFloat(windowID) * 30, y: 0, width: 29, height: 24),
                    isOnScreen: true, windowTitle: "", bundleID: "com.example.\(name)", pid: 1, axDescription: nil,
                    identityKey: "desc:\(name)")
    }

    func id(_ name: String) -> ItemIdentity { ItemIdentity(bundleID: "com.example.\(name)", key: "desc:\(name)") }

    /// A return recorded now goes back to its exact slot on the next launch, by its neighbours' identities (the handles
    /// are new).
    @Test func aReturnRecordedNowGoesBackToItsExactSlotOnTheNextLaunch() throws {
        defer { cleanUp() }
        let a = item(1, "A"), b = item(2, "B"), c = item(3, "C"), d = item(4, "D"), e = item(5, "E")
        let before: MenuBarLayout = [.alwaysHidden: [a, b], .hidden: [c, d, e], .visible: []]
        let run = ItemMemoryStore(defaults: defaults)
        #expect(run.notePendingReturn(of: d, in: before, among: [a, b, c, d, e]) == id("D"))
        #expect(run.notePendingReturn(of: a, in: before, among: [a, b, c, d, e]) == id("A"))

        let next = ItemMemoryStore(defaults: defaults)
        #expect(Set(next.keeper.pendingReturns.keys) == [id("A"), id("D")])
        let moved: MenuBarLayout = [.alwaysHidden: [item(12, "B")], .hidden: [item(13, "C"), item(15, "E")],
                                    .visible: [item(14, "D"), item(11, "A")]]
        func destination(_ name: String, _ windowID: CGWindowID) throws -> MoveDestination {
            try #require(next.keeper.pendingReturns[id(name)])
                .restorePlan(for: windowID, in: moved, controls: controls).destination(in: moved)
        }
        #expect(try destination("D", 14) == .leftOf(15))
        #expect(try destination("A", 11) == .leftOf(12))
    }
}
