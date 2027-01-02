import CoreGraphics
import Testing
@testable import FrostCore

/// The layout shown after a drop, before the menu bar has followed (`ArrangedLayout.moving`).
@Suite struct ArrangedLayoutMovingTests {
    func item(_ id: CGWindowID) -> MenuBarItem {
        MenuBarItem(windowID: id, frame: .zero, isOnScreen: true, windowTitle: "t\(id)",
                    bundleID: "b\(id)", pid: 1, axDescription: nil)
    }

    func ids(_ layout: MenuBarLayout) -> [MenuBarSection: [CGWindowID]] {
        layout.mapValues { $0.map(\.windowID) }
    }

    let base: MenuBarLayout = [.alwaysHidden: [], .hidden: [], .visible: []]

    @Test func movingWithinSectionUsesIndexAfterRemoval() {
        // [A,B,C] drop A before C → index 1 after removing A → [B,A,C]
        var layout = base
        layout[.hidden] = [item(1), item(2), item(3)]
        let result = ArrangedLayout.moving(1, to: .hidden, at: 1, in: layout)
        #expect(result[.hidden]?.map(\.windowID) == [2, 1, 3])
    }

    @Test func movingAcrossSections() {
        var layout = base
        layout[.hidden] = [item(1), item(2)]
        layout[.visible] = [item(3)]
        let result = ArrangedLayout.moving(2, to: .visible, at: 0, in: layout)
        #expect(ids(result) == [.alwaysHidden: [], .hidden: [1], .visible: [2, 3]])
    }

    @Test func movingClampsIndex() {
        var layout = base
        layout[.hidden] = [item(1)]
        let result = ArrangedLayout.moving(1, to: .alwaysHidden, at: 7, in: layout)
        #expect(ids(result) == [.alwaysHidden: [1], .hidden: [], .visible: []])
    }

    @Test func movingUnknownItemIsNoOp() {
        var layout = base
        layout[.hidden] = [item(1)]
        #expect(ids(ArrangedLayout.moving(9, to: .visible, at: 0, in: layout)) == ids(layout))
    }
}
