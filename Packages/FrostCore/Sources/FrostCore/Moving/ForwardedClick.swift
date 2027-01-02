import CoreGraphics

/// Which click the Frost Bar forwards to a hidden item, chosen from the click on its tile.
///
/// - Plain left click: a plain left click.
/// - Right click, or Control + left click: a right click (HID `rightMouseDown` / `rightMouseUp`). Many status items
///   show a different (secondary) menu on a right click, chosen by the current event's type; AXPress / AXShowMenu
///   deliver no mouse event, so only a real right click reliably reaches that menu.
/// - Option + left click: a plain left click. The menu bar receives the click and redelivers it to the app without its
///   modifier flags (measured: an Option click arrived as a plain one, also with Option held for real).
public enum ForwardedClick: Equatable, Sendable {
    case primary
    case secondary

    public enum Button: Equatable, Sendable { case left, right, other }

    /// Maps the click on a tile to the click to forward; nil for buttons that don't forward (e.g. the middle button).
    public static func kind(button: Button, control: Bool) -> ForwardedClick? {
        switch button {
        case .right: .secondary
        case .left where control: .secondary
        case .left: .primary
        case .other: nil
        }
    }

    /// The mouse button of the forwarded events.
    public var mouseButton: CGMouseButton { self == .secondary ? .right : .left }

    /// The down / up event types of the forwarded click.
    public var eventTypes: (down: CGEventType, up: CGEventType) {
        self == .secondary ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
    }

    /// Short name for logs.
    public var logName: String {
        switch self {
        case .primary: "left"
        case .secondary: "right"
        }
    }
}
