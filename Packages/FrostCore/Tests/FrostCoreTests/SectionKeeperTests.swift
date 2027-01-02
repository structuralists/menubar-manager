import Testing
import CoreGraphics
import Foundation
@testable import FrostCore

@Suite struct SectionKeeperTests {
    func item(_ id: CGWindowID, _ bundle: String?, _ name: String = "Item-0") -> MenuBarItem {
        MenuBarItem(windowID: id, frame: CGRect(x: CGFloat(id) * 30, y: 0, width: 29, height: 39), isOnScreen: false,
                    windowTitle: "", bundleID: bundle, pid: bundle == nil ? nil : 1, axDescription: nil,
                    identityKey: "desc:\(name)")
    }
    func id(_ bundle: String, _ name: String = "Item-0") -> ItemIdentity {
        ItemIdentity(bundleID: bundle, key: "desc:\(name)")
    }

    @Test func recordUpdatesTheMemory() {
        var keeper = SectionKeeper(memory: [id("com.d"): .visible])
        let items = [item(1, "com.a"), item(4, "com.d")]
        let recorded = keeper.record(item(4, "com.d"), in: .alwaysHidden, among: items)
        #expect(recorded)
        #expect(keeper.memory == [id("com.d"): .alwaysHidden])
        // Unresolved items can't be recorded.
        let unresolved = keeper.record(item(9, nil), in: .hidden, among: items)
        #expect(!unresolved)
    }

    @Test func sharedIdentitiesAreNotRecorded() {
        var keeper = SectionKeeper(memory: [id("com.x"): .hidden])
        let twins = [item(1, "com.x"), item(2, "com.x")]
        let shared = keeper.record(twins[0], in: .visible, among: twins)
        #expect(!shared)
        #expect(keeper.memory == [id("com.x"): .hidden])
    }

    @Test func aCompletedReturnIsDropped() {
        var keeper = SectionKeeper(pendingReturns: [id("com.x"): PendingReturn(section: .hidden)])
        let other = keeper.returnCompleted(id("com.y"))
        #expect(!other)
        let completed = keeper.returnCompleted(id("com.x"))
        #expect(completed)
        #expect(keeper.pendingReturns.isEmpty)
    }

    @Test func destinationsAreTheSectionBoundaries() {
        let controls = FrostControlWindows(icon: 100, hiddenSeparator: 101, alwaysHiddenSeparator: 102)
        #expect(SectionKeeper.destination(for: .hidden, controls: controls) == .leftOf(101))
        #expect(SectionKeeper.destination(for: .alwaysHidden, controls: controls) == .leftOf(102))
        #expect(SectionKeeper.destination(for: .visible, controls: controls) == .rightOf(100))
    }

    @Test func memoryRoundTripsSorted() throws {
        let memory: [ItemIdentity: MenuBarSection] = [id("com.b"): .visible, id("com.a", "Item-1"): .alwaysHidden,
                                                      id("com.a"): .hidden]
        let data = try SectionKeeper.encode(memory)
        #expect(try SectionKeeper.decode(data) == memory)
        let entries = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: String]])
        #expect(entries == [["bundleID": "com.a", "key": "desc:Item-0", "section": "hidden"],
                            ["bundleID": "com.a", "key": "desc:Item-1", "section": "alwaysHidden"],
                            ["bundleID": "com.b", "key": "desc:Item-0", "section": "visible"]])
    }

    @Test func unreadableMemoryThrows() {
        #expect(throws: (any Error).self) { try SectionKeeper.decode(Data("{}".utf8)) }
        #expect(throws: (any Error).self) {
            try SectionKeeper.decode(Data(#"[{"bundleID":"a","key":"b","section":"elsewhere"}]"#.utf8))
        }
    }
}
