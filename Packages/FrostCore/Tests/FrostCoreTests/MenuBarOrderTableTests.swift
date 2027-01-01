import Testing
@testable import FrostCore

struct MenuBarOrderTableTests {
    let table = ["clock": 0.0, "a": 100, "b": 200, "c": 300]

    @Test func goesBetweenTheTargetAndItsNeighbour() {
        #expect(MenuBarOrderTable.position(.left, of: "a", moving: "c", in: table) == 150)
        #expect(MenuBarOrderTable.position(.right, of: "b", moving: "c", in: table) == 150)
    }

    @Test func ignoresTheMovedItemsOldPlace() {
        #expect(MenuBarOrderTable.position(.left, of: "a", moving: "b", in: table) == 200)
    }

    @Test func goesPastTheOutermostItem() {
        #expect(MenuBarOrderTable.position(.left, of: "c", moving: "a", in: table) == 330)
    }

    @Test func needsAKnownTarget() {
        #expect(MenuBarOrderTable.position(.left, of: "x", moving: "a", in: table) == nil)
    }
}
