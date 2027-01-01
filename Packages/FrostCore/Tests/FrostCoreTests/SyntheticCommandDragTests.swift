import CoreGraphics
import Testing
@testable import FrostCore

/// Creates the events only; nothing is posted.
struct SyntheticCommandDragTests {
    @Test func everyEventOfADragCarriesItsNonzeroNumber() throws {
        let drag = SyntheticCommandDrag()
        #expect(drag.eventNumber > 0)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            let event = try #require(drag.event(type, at: CGPoint(x: 10, y: 15)))
            #expect(event.type == type)
            #expect(event.getIntegerValueField(.mouseEventNumber) == drag.eventNumber)
            #expect(event.flags.contains(.maskCommand))
            #expect(event.location == CGPoint(x: 10, y: 15))
        }
    }

    @Test func theNextDragGetsAnotherNumber() {
        #expect(SyntheticCommandDrag().eventNumber != SyntheticCommandDrag().eventNumber)
    }
}
