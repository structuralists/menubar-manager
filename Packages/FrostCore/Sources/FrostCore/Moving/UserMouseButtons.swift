import CoreGraphics

/// Whether the user is holding a mouse button, for work that must not start meanwhile. Read from the HID system state.
public enum UserMouseButtons {
    public static var isAnyHeld: Bool {
        [CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.hidSystemState, button: $0) }
    }
}
