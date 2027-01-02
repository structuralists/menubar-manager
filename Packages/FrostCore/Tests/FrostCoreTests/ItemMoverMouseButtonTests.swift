import Testing
import CoreGraphics
@testable import FrostCore

/// A move waits until the user has let go of the mouse buttons: they may be dragging the same icon.
@MainActor @Suite struct ItemMoverMouseButtonTests {
    let mover = ItemMover()

    @Test func returnsAtOnceWhenNoButtonIsHeld() async throws {
        var checks = 0
        mover.isMouseButtonHeld = { checks += 1; return false }
        try await mover.waitForMouseButtonsReleased(timeout: .zero)
        #expect(checks == 1)
    }

    @Test func waitsUntilTheUserLetsGo() async throws {
        var remaining = 3
        mover.isMouseButtonHeld = { remaining -= 1; return remaining >= 0 }
        try await mover.waitForMouseButtonsReleased(timeout: .seconds(5), poll: .milliseconds(1))
        #expect(remaining < 0)
    }

    @Test func givesUpWhenTheButtonStaysDown() async {
        mover.isMouseButtonHeld = { true }
        await #expect(throws: ItemMoveError.mouseButtonHeld) {
            try await mover.waitForMouseButtonsReleased(timeout: .milliseconds(20), poll: .milliseconds(1))
        }
    }

    @Test func waitsLessWhileShuttingDown() {
        #expect(ItemMover.mouseReleaseTimeout(isShuttingDown: true) < ItemMover.mouseReleaseTimeout(isShuttingDown: false))
    }
}
