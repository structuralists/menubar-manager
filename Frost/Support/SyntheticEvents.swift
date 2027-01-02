import AppKit

/// Mouse events Frost synthesizes itself (a forwarded click) also reach Frost's own event monitors.
/// Monitors that react to "the user clicked somewhere" (close the Frost Bar, collapse on an outside click) must ignore
/// them.
enum SyntheticEvents {
    /// Whether `event` was posted by this process (`CGEvent` records the posting process).
    static func isPostedByFrost(_ event: NSEvent) -> Bool {
        guard let cgEvent = event.cgEvent else { return false }
        return cgEvent.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier)
    }
}
