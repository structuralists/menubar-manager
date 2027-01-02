import CoreGraphics
import ScreenCaptureKit

/// Reuses `SCShareableContent` (including off-screen windows): each fetch takes about 20–30 ms, and the layout
/// editor captures every few seconds.
///
/// The cache is refetched when the set of displays changes or it is older than `maxAge`.
@MainActor
public final class ShareableContentCache {
    public static let maxAge: Duration = .seconds(30)

    private let maxAge: Duration
    private var content: SCShareableContent?
    private var displayIDs: Set<CGDirectDisplayID> = []
    private var fetchedAt: ContinuousClock.Instant?
    private var expirationTask: Task<Void, Never>?

    public init(maxAge: Duration = ShareableContentCache.maxAge) {
        self.maxAge = maxAge
    }

    public func current() async -> SCShareableContent? {
        if let content, let fetchedAt, ContinuousClock.now - fetchedAt < maxAge,
           displayIDs == Self.activeDisplayIDs() {
            return content
        }
        return await refresh()
    }

    /// Discards the cache (e.g. when the display configuration changes or after `maxAge` idle).
    public func invalidate() {
        let hadContent = content != nil
        expirationTask?.cancel()
        expirationTask = nil
        content = nil
        displayIDs = []
        fetchedAt = nil
        if hadContent { MemoryRelief.releaseUnusedHeap() }
    }

    private func refresh() async -> SCShareableContent? {
        guard let fresh = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        else {
            invalidate()
            return nil
        }
        content = fresh
        displayIDs = Set(fresh.displays.map(\.displayID))
        fetchedAt = .now
        scheduleExpiration()
        return fresh
    }

    /// Releases the cached `SCShareableContent` once it is too old to reuse, instead of holding onto every system
    /// window / display / running app snapshot indefinitely while idle.
    private func scheduleExpiration() {
        expirationTask?.cancel()
        let delay = maxAge
        expirationTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.invalidate()
        }
    }

    private static func activeDisplayIDs() -> Set<CGDirectDisplayID> {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return Set(ids.prefix(Int(count)))
    }
}
