import Testing
import CoreGraphics
@testable import FrostCore

@MainActor @Suite struct ItemMoverTests {
    func f(_ x: CGFloat, _ w: CGFloat = 29) -> CGRect { CGRect(x: x, y: 0, width: w, height: 39) }

    // Measured expandedAll: [Y 1468][AH 1497 w16][X 1513][H 1542 w16][Icon 1558][V 1587]
    var frames: [CGWindowID: CGRect] {
        [1: f(1468), 2: f(1497, 16), 3: f(1513), 4: f(1542, 16), 5: f(1558), 6: f(1587)]
    }

    @Test func satisfiedWhenImmediatelyLeftOfTarget() {
        #expect(ItemMover.isSatisfied(3, .leftOf(4), frames: frames))
        #expect(!ItemMover.isSatisfied(3, .leftOf(5), frames: frames))
        #expect(!ItemMover.isSatisfied(6, .leftOf(1), frames: frames))
    }

    @Test func satisfiedWhenImmediatelyRightOfTarget() {
        #expect(ItemMover.isSatisfied(6, .rightOf(5), frames: frames))
        #expect(!ItemMover.isSatisfied(6, .rightOf(4), frames: frames))
        #expect(!ItemMover.isSatisfied(1, .rightOf(6), frames: frames))
    }

    @Test func notSatisfiedWhenItemMissing() {
        #expect(!ItemMover.isSatisfied(99, .leftOf(4), frames: frames))
    }

    @Test func orderIgnoresDictionaryOrderAndHandlesOffscreenItems() {
        // collapsed: items pushed off screen are at negative x.
        let collapsed: [CGWindowID: CGRect] = [6: f(1587), 1: f(-8532), 4: f(-3458, 5016), 3: f(-3487),
                                               2: f(-8503, 5016), 5: f(1558)]
        #expect(ItemMover.isSatisfied(3, .leftOf(4), frames: collapsed))
        #expect(ItemMover.isSatisfied(3, .rightOf(2), frames: collapsed))
    }

    func item(_ id: CGWindowID, x: CGFloat, onScreen: Bool) -> MenuBarItem {
        MenuBarItem(windowID: id, frame: f(x), isOnScreen: onScreen, windowTitle: "t\(id)", bundleID: "b\(id)",
                    pid: 1, axDescription: nil)
    }
    let display = CGRect(x: 0, y: 0, width: 1800, height: 1169)

    @Test func onlyItemsWithinTheDisplayCountAsObscured() {
        // The layout editor badges "doesn't fit" only for these: pushed-out items (left of the display) don't count.
        #expect(ItemMover.isObscured(item(3, x: 907, onScreen: false), displayBounds: display))
        #expect(!ItemMover.isObscured(item(3, x: -3500, onScreen: false), displayBounds: display))
        #expect(!ItemMover.isObscured(item(3, x: 1513, onScreen: true), displayBounds: display))
    }
}
