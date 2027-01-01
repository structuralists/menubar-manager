import CoreGraphics
import Foundation
import Testing
@testable import FrostCore

/// A move through the order table, on a menu bar that is laid out from a table in memory.
@MainActor struct ItemMoverOrderTableTests {
    private final class Bar {
        var table: [String: Double]
        /// What is drawn: the number each entry had when the bar was last laid out.
        var drawn: [String: Double]
        var appliesChanges = true
        /// The icon each entry moves.
        var icons: [String: CGWindowID]

        init(table: [String: Double], icons: [String: CGWindowID]) {
            self.table = table
            drawn = table
            self.icons = icons
        }

        func write(_ new: [String: Double]) -> Bool {
            table = new
            if appliesChanges { drawn = new }
            return true
        }

        var items: [MenuBarItem] {
            icons.map { entry, id in
                MenuBarItem(windowID: id, frame: CGRect(x: 2000 - (drawn[entry] ?? 0), y: 0, width: 10, height: 24),
                            isOnScreen: true, windowTitle: "", bundleID: "app.\(id)", pid: pid_t(id % 1000), axDescription: nil,
                            identityKey: "idx:0")
            }
        }
    }

    private let defaults: UserDefaults
    private let names: OrderTableNames
    private let bar: Bar
    private let mover = ItemMover(scanner: MenuBarItemScanner())

    init() throws {
        let suite = "ItemMoverOrderTableTests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(["app.1\u{1}idx:0": "a", "app.2\u{1}idx:0": "b", "app.3\u{1}idx:0": "c"], forKey: "orderTableEntries.v1")
        names = OrderTableNames(defaults: defaults)
        defaults.removePersistentDomain(forName: suite)
        let owner = try #require(MenuBarOrderTable.ownerNames(pid: getpid()).first)
        let divider = FrostControlLocator.accessibilityHiddenTitle, pair = divider + FrostControlLocator.pairSuffix
        bar = Bar(table: ["a": 100, "b": 200, "c": 300, "stale": 50, "status:\(owner)::\(divider)": 600,
                          "status:\(owner)::\(pair)": 550],
                  icons: ["a": 1, "b": 2, "c": 3,
                          "status:\(owner)::\(divider)": AXMenuBarInventory.ownWindowID(autosaveName: divider),
                          "status:\(owner)::\(pair)": AXMenuBarInventory.ownWindowID(autosaveName: pair)])
        mover.mechanism = .directOnTarget
        mover.orderPoll = .milliseconds(1)
        mover.orderTableNames = names
        mover.axItems = { [bar] in bar.items }
        mover.readOrderTable = { [bar] in bar.table }
        mover.writeOrderTable = { [bar] in bar.write($0) }
    }

    private func moveFirstLeftOfThird() async -> ItemMoveError? {
        do {
            try await mover.transaction { try await mover.move(1, to: .leftOf(3), waitingForEntry: false) }
            return nil
        } catch { return error as? ItemMoveError }
    }

    @Test func movesAnIcon() async {
        #expect(await moveFirstLeftOfThird() == nil)
        #expect(!mover.isOrderIgnored)
    }

    @Test func saysThatMacOSIgnoresTheTableAndKeepsThePair() async {
        bar.appliesChanges = false
        let before = bar.table
        #expect(await moveFirstLeftOfThird() == .orderIgnored)
        #expect(mover.isOrderIgnored)
        #expect(bar.table == before)
        #expect(names.known["app.1\u{1}idx:0"] == "a")
        bar.appliesChanges = true
        #expect(await moveFirstLeftOfThird() == nil)
        #expect(!mover.isOrderIgnored)
    }

    @Test func forgetsAPairWhenAnotherIconMoved() async {
        // The table has the entries of two icons the wrong way round.
        bar.icons["a"] = 2
        bar.icons["b"] = 1
        #expect(await moveFirstLeftOfThird() == .entryUnknown)
        #expect(names.known["app.1\u{1}idx:0"] == nil)
        #expect(!mover.isOrderIgnored)
    }

    @Test func keepsAPairWhenNothingMovedAlthoughTheTableWorks() async {
        bar.icons["a"] = nil
        bar.icons["stale"] = 1
        #expect(await moveFirstLeftOfThird() == .didNotMove)
        #expect(names.known["app.1\u{1}idx:0"] == "a")
        #expect(!mover.isOrderIgnored)
    }

    @Test func iconsThatComeOrGoDoNotCountAsMoved() {
        #expect(!ItemMover.didAnotherMove(than: 1, from: [1, 2, 3], to: [2, 3, 4, 1]))
        #expect(!ItemMover.didAnotherMove(than: 1, from: [1, 2, 3], to: [3, 1]))
        #expect(ItemMover.didAnotherMove(than: 1, from: [1, 2, 3], to: [1, 3, 2]))
    }
}
