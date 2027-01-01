import CoreGraphics
import Synchronization

/// Makes the mouse events of one synthesized ⌘-drag on macOS 27 (`ItemMover.postDirectDrag`, `OwnItemDrag`).
///
/// Every event carries the same nonzero `mouseEventNumber`, as the events of a real press do. Without it macOS 27.2
/// often refused the status item drag (WindowServer: "no client initiated window drag trait gesture to activate for
/// mouse"). It is not enough on its own: at other times the system began a numbered drag, took one movement and then
/// ignored the rest, so the item stayed where it was. The cause of that is not known.
public struct SyntheticCommandDrag {
    private static let lastNumber = Mutex<Int64>(0)

    private let source: CGEventSource?
    /// The number all events of this drag share; the next drag gets another one.
    let eventNumber: Int64

    public init() {
        source = CGEventSource(stateID: .hidSystemState)
        eventNumber = Self.lastNumber.withLock { number in
            number = number % Int64(Int16.max) + 1
            return number
        }
    }

    /// One left-button event of the drag at `point` (CG coordinates) with ⌘ held; nil if the system can't create it.
    public func event(_ type: CGEventType, at point: CGPoint) -> CGEvent? {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: .left) else { return nil }
        event.flags = .maskCommand
        event.setIntegerValueField(.mouseEventNumber, value: eventNumber)
        return event
    }
}
