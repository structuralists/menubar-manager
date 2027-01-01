import CoreGraphics
import Foundation
import Testing
@testable import FrostCore

@MainActor struct OrderTableNamesTests {
    private func item(_ id: CGWindowID, maxX: CGFloat, width: CGFloat = 34, bundle: String = "com.example.app",
                      pid: pid_t = 100) -> MenuBarItem {
        MenuBarItem(windowID: id, frame: CGRect(x: maxX - width, y: 0, width: width, height: 24), isOnScreen: true,
                    windowTitle: "", bundleID: bundle, pid: pid, axDescription: nil, identityKey: "idx:\(id)")
    }

    private var system: [MenuBarItem] {
        [item(90, maxX: 1900, width: 117, bundle: "com.apple.MenuBarAgent", pid: 1),
         item(91, maxX: 1767, width: 26, bundle: "com.apple.MenuBarAgent", pid: 1)]
    }

    /// Numbers as macOS 27.2 wrote them for these places.
    private func match(_ entries: [String: Double], _ drawn: [MenuBarItem]) -> [CGWindowID: String] {
        OrderTableNames.match(drawn, entries: entries, among: system + drawn,
                              table: entries.merging(["module:BentoBox-0": 117]) { a, _ in a })
    }

    @Test func pairsByPlaceAndIgnoresLeftovers() {
        let pairs = match(["first": 193, "second": 853, "leftover": 500], [item(1, maxX: 1684), item(2, maxX: 1015)])
        #expect(pairs == [1: "first", 2: "second"])
    }

    @Test func pairsNothingWhenAnIconHasNoEntry() {
        #expect(match(["first": 193, "leftover": 500], [item(1, maxX: 1684), item(2, maxX: 1015)]).isEmpty)
    }

    @Test func pairsNothingWhenALeftoverLiesAtTheSamePlace() {
        #expect(match(["first": 193, "leftover": 190], [item(1, maxX: 1684)]).isEmpty)
    }

    @Test func theOtherIconsTellWhichOfTwoEntriesIsRight() {
        let pairs = match(["first": 193, "leftover": 205, "second": 853], [item(1, maxX: 1684), item(2, maxX: 1024)])
        #expect(pairs == [1: "first", 2: "second"])
    }

    @Test func pairsNothingFromNumbersFrostWrote() {
        #expect(match(["first": 193.5], [item(1, maxX: 1684)]).isEmpty)
    }

    @Test func remembersPairsAcrossLaunches() throws {
        let suite = "OrderTableNamesTests", defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let icon = item(1, maxX: 1684)
        defaults.set(["com.example.app\u{1}idx:1": "second"], forKey: "orderTableEntries.v1")
        let names = OrderTableNames(defaults: defaults)
        #expect(names.entry(of: icon, among: [icon], in: ["second": 1]) == "second")
        #expect(names.entry(of: icon, among: [icon], in: ["first": 1]) == nil)
    }
}

struct StableIdentityKeysTests {
    private func make() -> StableIdentityKeys<Int> {
        var keys = StableIdentityKeys<Int> { $0 == $1 }
        _ = keys.keys(for: [1, 2], derived: ["idx:0", "idx:1"], isComplete: false)
        return keys
    }

    @Test func aHiddenIconDoesNotShiftTheOthers() {
        var keys = make()
        #expect(keys.keys(for: [2], derived: ["idx:0"], isComplete: false) == ["idx:1"])
        #expect(keys.keys(for: [1, 2], derived: ["idx:0", "idx:1"], isComplete: false) == ["idx:0", "idx:1"])
    }

    @Test func aNewUnnamedIconWaitsUntilAllAreShown() {
        var keys = make()
        #expect(keys.keys(for: [2, 3], derived: ["idx:0", "idx:1"], isComplete: false) == ["idx:1", nil])
        #expect(keys.keys(for: [2, 4], derived: ["idx:0", "desc:New"], isComplete: false) == ["idx:1", "desc:New"])
        #expect(keys.keys(for: [1, 2, 3, 4], derived: ["a", "b", "c", "d"], isComplete: false) == ["a", "b", "c", "d"])
    }

    @Test func aRemovedIconsKeyIsFreeOnceAllAreShown() {
        var keys = make()
        #expect(keys.keys(for: [2], derived: ["idx:0"], isComplete: true) == ["idx:1"])
        #expect(keys.keys(for: [2, 3], derived: ["idx:0", "idx:1"], isComplete: false) == ["idx:1", "idx:0"])
    }

    /// When the app removes its first icon, the second one takes over its element.
    @Test func theOrderGoesBeforeTheElement() {
        var keys = make()
        #expect(keys.keys(for: [1], derived: ["idx:0"], byOrder: [0: "idx:1"], isComplete: false) == ["idx:1"])
        #expect(keys.keys(for: [1], derived: ["idx:0"], isComplete: false) == ["idx:1"])
    }

    @Test func theLastOfSeveralIconsWithOneTextKeepsItsNumber() {
        var keys = StableIdentityKeys<Int> { $0 == $1 }
        _ = keys.keys(for: [1, 2], derived: ["desc:Fan#0", "desc:Fan#1"], isComplete: false)
        #expect(keys.keys(for: [2], derived: ["desc:Fan"], isComplete: false) == ["desc:Fan#1"])
    }
}

struct OrderTableKeysTests {
    private func icon(_ key: String, x: CGFloat, app: String = "app") -> OrderTableKeys.Icon {
        .init(bundleID: app, derivedKey: key, frame: CGRect(x: x, y: 0, width: 30, height: 24))
    }

    private let order = OrderTableKeys(numbers: ["app": ["idx:0": 400, "idx:1": 200], "other": ["desc:A": 100, "desc:B": 300]],
                                       own: [.init(x: 650, number: 350)])

    @Test func tellsWhichIconIsLeftByItsNeighbours() {
        let others = [icon("desc:A", x: 900, app: "other"), icon("desc:B", x: 700, app: "other")]
        #expect(order.keys(for: others + [icon("idx:0", x: 800)]) == [2: "idx:1"])
        #expect(order.keys(for: others + [icon("idx:0", x: 600)]) == [2: "idx:0"])
    }

    @Test func saysNothingWhenAllAreDrawnOrNothingIsBetweenThem() {
        #expect(order.keys(for: [icon("idx:0", x: 600), icon("idx:1", x: 800)]).isEmpty)
        let noneBetween = OrderTableKeys(numbers: ["app": ["idx:0": 400, "idx:1": 390]], own: [.init(x: 900, number: 100)])
        #expect(noneBetween.keys(for: [icon("idx:0", x: 800)]).isEmpty)
    }
}
