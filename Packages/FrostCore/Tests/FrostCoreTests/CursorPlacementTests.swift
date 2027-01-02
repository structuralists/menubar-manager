import CoreGraphics
import Testing
@testable import FrostCore

struct CursorPlacementTests {
    let landed = CGRect(x: 1100, y: 0, width: 30, height: 24)

    @Test func pointToRestAtBeforeAForwardedClick() {
        // Elsewhere (the Frost Bar tile): one jump to the item's centre.
        #expect(CursorPlacement.restingPoint(forClickOn: landed, cursor: CGPoint(x: 900, y: 60))
                    == CGPoint(x: 1115, y: 12))
        // Already there: no warp.
        #expect(CursorPlacement.restingPoint(forClickOn: landed, cursor: CGPoint(x: 1115, y: 12)) == nil)
        #expect(CursorPlacement.restingPoint(forClickOn: landed, cursor: CGPoint(x: 1115.3, y: 12.2)) == nil)
    }
}
