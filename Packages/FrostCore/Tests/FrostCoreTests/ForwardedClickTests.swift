import CoreGraphics
import Testing
@testable import FrostCore

@Suite struct ForwardedClickTests {
    @Test func mapsTileClicksToForwardedClicks() {
        #expect(ForwardedClick.kind(button: .left, control: false) == .primary)
        #expect(ForwardedClick.kind(button: .right, control: false) == .secondary)
        #expect(ForwardedClick.kind(button: .left, control: true) == .secondary)
        #expect(ForwardedClick.kind(button: .other, control: false) == nil)
    }

    @Test func eventsMatchTheKind() {
        #expect(ForwardedClick.secondary.mouseButton == .right)
        #expect(ForwardedClick.secondary.eventTypes.down == .rightMouseDown)
        #expect(ForwardedClick.secondary.eventTypes.up == .rightMouseUp)
        #expect(ForwardedClick.primary.mouseButton == .left)
        #expect(ForwardedClick.primary.eventTypes.down == .leftMouseDown)
        #expect(ForwardedClick.primary.eventTypes.up == .leftMouseUp)
    }
}
