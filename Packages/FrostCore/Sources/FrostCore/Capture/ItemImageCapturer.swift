import AppKit
import CryptoKit
import Observation
import ScreenCaptureKit

/// Captures menu bar item images with ScreenCaptureKit, cached by windowID (glyph `tones` are cached too).
///
/// Captures are also persisted to disk (`ItemImageDiskCache`, keyed by `ItemIdentity` + menu bar appearance + scale):
/// after Frost relaunches, `missing(_:)` / `loadCached(_:)` first fill in the current items' images from disk; only
/// items that are not on disk either need a temporary menu bar expansion to capture.
///
/// Captures are always rendered at the item's size in points:
/// `Image(decorative: cgImage, scale: 1).resizable().frame(width: item.frame.width, height: item.frame.height)`.
@MainActor
@Observable
public final class ItemImageCapturer {
    public private(set) var images: [CGWindowID: CGImage] = [:]
    /// One-to-one with `images`: each capture's glyph tone, used to pick the tile background.
    public private(set) var tones: [CGWindowID: GlyphTone] = [:]
    /// One-to-one with `images`: monochrome glyph / colored icon (`GlyphStyle`); decides how Frost Bar shows
    /// the capture.
    public private(set) var styles: [CGWindowID: GlyphStyle] = [:]
    /// Template image of a monochrome glyph (`GlyphMask`), tinted with the foreground color by Frost Bar;
    /// nil for colored icons.
    public private(set) var templates: [CGWindowID: CGImage] = [:]
    /// One-to-one with `images`: the capture's size (points, i.e. captured pixels ÷ scale). Frost Bar displays the
    /// capture and sizes the tile by this rather than by the item's current frame: the layout is frozen during live
    /// refresh, so a new capture of an item whose width changed (e.g. longer text) is not stretched.
    public private(set) var sizes: [CGWindowID: CGSize] = [:]

    /// `SCShareableContent` cache used for captures.
    @ObservationIgnored public let contentCache = ShareableContentCache()
    /// Fingerprint of each capture's pixels (`PixelFingerprint`: dimensions + SHA-256), used to detect "the new
    /// capture is identical to the existing one" without keeping a full uncompressed BGRA copy in memory.
    @ObservationIgnored private var pixelFingerprints: [CGWindowID: PixelFingerprint] = [:]
    @ObservationIgnored private var lastFallbackCount = 0
    /// macOS 27: items whose crop was background only in the most recent capture (log only on change).
    @ObservationIgnored private var lastUndrawnCount = 0
    /// Display hosting the scanned menu bar (the active menu bar, `MenuBarItemScanner.menuBarDisplay`); strip capture
    /// and scale follow it. Injected by the app layer; defaults to the main display.
    @ObservationIgnored public var menuBarDisplayID: () -> CGDirectDisplayID = { CGMainDisplayID() }

    /// Which menu bar this is (`MenuBarBackend`). On macOS 27 there are no per-item windows to include in a strip
    /// filter and no window list to read frames from, so the strip is captured from the display and the glyphs are
    /// lifted out of it (`StripGlyphExtraction`). Injected by the app layer.
    @ObservationIgnored public var backend: MenuBarBackend = .windowList

    /// The items' frames right now, for the "did it move during the capture" check: the window list on macOS 26, the
    /// Accessibility scan on macOS 27 (where the window list has nothing to say). Injected by the app layer.
    @ObservationIgnored public var itemFrames: () -> [CGWindowID: CGRect] = { [:] }

    /// Incremented on appearance changes; if it changes during a capture, that round's (old-appearance) results
    /// are discarded.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?

    /// nil = no disk cache.
    @ObservationIgnored private let diskCache: ItemImageDiskCache?
    /// Expired entries are pruned at the first disk cache access, then once a day.
    @ObservationIgnored private var pruneSchedule = PeriodicSchedule(interval: .seconds(24 * 3600))
    /// Disk writes per item at most once per `diskWriteInterval` (the layout editor keeps recapturing
    /// changing icons); the newest held-back capture is written when due, or by `flushDiskCache()`.
    @ObservationIgnored private var diskWrites = DiskWriteThrottle<ItemImageCacheKey, DiskWrite>(
        interval: ItemImageCapturer.diskWriteInterval)
    public static let diskWriteInterval: Duration = .seconds(60)

    /// A capture to write to the disk cache.
    struct DiskWrite: Sendable {
        let image: CGImage
        let tone: GlyphTone
        let style: GlyphStyle
    }
    /// Keys already looked up on disk this run with no usable entry (avoids rereading the disk every time the panel
    /// opens). Removed once a new capture is taken.
    @ObservationIgnored private var diskMisses: Set<ItemImageCacheKey> = []
    /// Captures taken with the previous appearance (see `appearanceDidChange`): still shown, but replaced by the disk
    /// cache entry for the new appearance or the next capture, and reported by `missing(_:)`.
    @ObservationIgnored private var stale: Set<CGWindowID> = []

    public init(diskCache: ItemImageDiskCache? = ItemImageDiskCache.defaultDirectory.map(ItemImageDiskCache.init)) {
        self.diskCache = diskCache
        // Glyph colors change with the appearance (light/dark): captures must be retaken.
        appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
        // KVO callbacks have no thread guarantee; hop back to the main actor.
            Task { @MainActor in self?.appearanceDidChange() }
        }
    }

    /// The appearance changed: captures in flight (old appearance) are discarded, but the existing images stay on
    /// screen until fresh ones arrive, so the Frost Bar and the layout editor never blank every tile or resize twice
    /// (monochrome glyphs are template-tinted in the Frost Bar anyway). They are marked stale: `loadCached` replaces
    /// them with the disk cache entries for the new appearance, and `missing` reports them so they are recaptured.
    public func appearanceDidChange() {
        generation += 1
        stale.formUnion(images.keys)
        pixelFingerprints.removeAll()
        diskMisses.removeAll()
    }

    /// Returns the items in `images` that have no current capture (none yet, or a stale one from the previous
    /// appearance), for the caller to capture. Fills from the disk cache first (see `loadCached(_:)`).
    public func missing(_ items: [MenuBarItem]) -> [MenuBarItem] {
        loadCached(items)
        return items.filter { images[$0.windowID] == nil || stale.contains($0.windowID) }
    }

    /// Fills in, from the disk cache, items in `items` that have no capture yet (entries for the current menu bar
    /// appearance and the scanned display's scale). Synchronous: the Frost Bar calls it right before showing the panel
    /// for anything `preloadCached(_:)` hasn't loaded yet.
    ///
    /// Skips: items with unknown ownership (unstable identity); items whose identity is duplicated within `items`
    /// (indistinguishable); entries whose height does not match the item's (another menu bar height). An entry of a
    /// different width (a text item whose content changed) is used anyway, drawn at its own width: an old picture of
    /// the item until a capture replaces it is better than a blank placeholder. Prunes entries not seen for 30 days in
    /// the background (at most once a day).
    public func loadCached(_ items: [MenuBarItem]) {
        guard let diskCache else { return }
        let requests = cacheRequests(items)
        guard !requests.isEmpty else { return }
        let prepared = requests.map { Self.prepare($0, from: diskCache) }
        apply(prepared, for: requests, from: diskCache, generation: generation)
    }

    /// Like `loadCached(_:)`, but reads, decodes and classifies the entries off the main actor, so it can run at launch
    /// without blocking the main thread: the Frost Bar's first open then finds the images in memory and shows them
    /// already decoded. Items captured meanwhile keep their fresh capture; an appearance change during the load
    /// discards the result.
    public func preloadCached(_ items: [MenuBarItem]) async {
        guard let diskCache else { return }
        let requests = cacheRequests(items)
        guard !requests.isEmpty else { return }
        let startGeneration = generation
        let prepared = await Task.detached(priority: .userInitiated) {
            requests.map { request in
                autoreleasepool { Self.prepare(request, from: diskCache) }
            }
        }.value
        apply(prepared, for: requests, from: diskCache, generation: startGeneration)
    }

    /// One disk cache lookup: the item, its key, and the pixel size its capture must have.
    struct CacheRequest: Sendable {
        let windowID: CGWindowID
        let key: ItemImageCacheKey
        /// Keys the entry may still be stored under (`ItemImageCacheKey.earlierKeys`): the first hit is moved to `key`.
        let earlierKeys: [ItemImageCacheKey]
        /// nil when the item's height isn't known (`MenuBarItem.isReported`): a picture of any height is accepted.
        let pixelHeight: Int?
        let scale: CGFloat
    }

    /// A disk-cached capture ready to store: decoded and copied (`PixelCopy`), classified, with its template.
    /// Compact fingerprint of a capture's pixel buffer (dimensions + SHA-256 digest).
    struct PixelFingerprint: Equatable, Sendable {
        let width: Int
        let height: Int
        let sha256: SHA256.Digest

        init(_ copy: PixelCopy) {
            width = copy.image.width
            height = copy.image.height
            sha256 = SHA256.hash(data: copy.bytes)
        }
    }

    struct PreparedCapture: Sendable {
        let image: CGImage
        let fingerprint: PixelFingerprint
        let tone: GlyphTone
        let style: GlyphStyle
        let template: CGImage?
    }

    /// The lookups `loadCached` / `preloadCached` need for `items` (items without a capture yet, with a stable and
    /// unique identity, not already known to be missing from the disk cache). Prunes the disk cache once.
    private func cacheRequests(_ items: [MenuBarItem]) -> [CacheRequest] {
        guard diskCache != nil else { return [] }
        pruneIfDue()
        let appearance = Self.currentAppearance
        let scale = menuBarScale
        let counts = Dictionary(items.compactMap(\.identity).map { ($0, 1) }, uniquingKeysWith: +)
        return items.compactMap { item in
            guard images[item.windowID] == nil || stale.contains(item.windowID), let identity = item.identity,
                  counts[identity] == 1 else { return nil }
            let key = ItemImageCacheKey(identity: identity, appearance: appearance, scale: Int(scale))
            guard !diskMisses.contains(key) else { return nil }
            return CacheRequest(windowID: item.windowID, key: key, earlierKeys: key.earlierKeys(of: item),
                                pixelHeight: item.isReported ? Int((item.frame.height * scale).rounded()) : nil,
                                scale: scale)
        }
    }

    /// Reads and prepares one entry (callable off the main actor); nil when it is missing, its height doesn't match
    /// the item's, or it has no visible pixels.
    nonisolated private static func prepare(_ request: CacheRequest, from diskCache: ItemImageDiskCache)
        -> PreparedCapture? {
        guard let cached = diskCache.load(request.key, migratingFrom: request.earlierKeys),
              request.pixelHeight.map({ abs(cached.image.height - $0) <= 1 }) ?? true,
              let copy = PixelCopy(cached.image), copy.hasVisiblePixels
        else { return nil }
        var template: CGImage?
        if case .monochrome(let tone) = cached.style { template = GlyphMask.make(from: copy.image, tone: tone) }
        return PreparedCapture(image: copy.image, fingerprint: PixelFingerprint(copy), tone: cached.tone,
                               style: cached.style, template: template)
    }

    /// Copies and classifies a fresh capture (callable off the main actor); nil when it has no visible pixels (a
    /// window caught mid-move or not drawn yet: storing it would blank the tile). `unchanged` when its pixels equal
    /// `previous` (then it isn't classified).
    nonisolated private static func prepareFresh(_ image: CGImage, previous: PixelFingerprint?) -> FreshCapture? {
        guard let copy = PixelCopy(image), copy.hasVisiblePixels else { return nil }
        let fingerprint = PixelFingerprint(copy)
        if fingerprint == previous { return .unchanged }
        let style = GlyphStyle.of(copy.image)
        var template: CGImage?
        if case .monochrome(let tone) = style { template = GlyphMask.make(from: copy.image, tone: tone) }
        return .changed(PreparedCapture(image: copy.image, fingerprint: fingerprint, tone: GlyphTone.of(copy.image),
                                        style: style, template: template))
    }

    enum FreshCapture: Sendable {
        case unchanged
        case changed(PreparedCapture)
    }

    private func apply(_ prepared: [PreparedCapture?], for requests: [CacheRequest], from diskCache: ItemImageDiskCache,
                       generation startGeneration: Int) {
        guard generation == startGeneration else { return }
        var loaded: [ItemImageCacheKey] = []
        for (request, capture) in zip(requests, prepared) {
            guard let capture else {
                diskMisses.insert(request.key)
                continue
            }
            // Captured while the entry was loading: keep the fresh capture.
            guard images[request.windowID] == nil || stale.contains(request.windowID) else { continue }
            store(capture.image, tone: capture.tone, style: capture.style, template: capture.template,
                  scale: request.scale, for: request.windowID)
            pixelFingerprints[request.windowID] = capture.fingerprint
            stale.remove(request.windowID)
            loaded.append(request.key)
        }
        guard !loaded.isEmpty else { return }
        FrostLog.capture.notice("loaded \(loaded.count) item image(s) from the disk cache")
        Task.detached(priority: .utility) { diskCache.touch(loaded) }
    }

    /// Captures the given items (may be a subset of all items, e.g. the result of `missing(_:)`) and returns the
    /// captured ones. Only items with `isOnScreen == true` are captured: capturing an off-screen window (pushed out /
    /// under the notch) fails (SCStream −3811), and those items keep their old cache.
    ///
    /// First captures one menu bar strip covering these items (containing only their windows, transparent background;
    /// see `StripCrop`), then crops each item by its frame; items whose frame differs before and after the capture
    /// (still moving) or that cannot be cropped fall back to per-window capture. Items whose pixels are identical to
    /// the existing capture are not updated (no redraw, no reclassification, no disk write): the vast majority of
    /// icons do not change.
    ///
    /// Caches of windows that no longer exist are cleared; caches of still-existing windows outside the given set are
    /// kept. New captures are also written to the disk cache (overwriting old entries), each item at most once per
    /// `diskWriteInterval` (see `flushDiskCache()`).
    public func capture(_ items: [MenuBarItem]) async {
        guard CGPreflightScreenCaptureAccess() else { return }
        if backend == .accessibility {
            await captureFromMenuBarStrip(items)
            return
        }
        let startGeneration = generation
        let appearance = Self.currentAppearance
        let targets = items.filter(\.isOnScreen)
        guard let content = await contentCache.content(containing: Set(targets.map(\.windowID))) else { return }
        let windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        let scale = menuBarScale
        let strip = await captureStrip(targets, windows: windows, displays: content.displays, scale: scale)
        var fresh = strip.images
        // Latest frame of each item (per-window capture sizes by it).
        var latest = targets
        if !strip.moved.isEmpty {
            // Some items moved during the capture (e.g. a text item on the left just got wider, shifting the items
            // after it): capture the strip again at the moved frames, which have usually settled; only items that
            // are still inconsistent are captured one by one.
            let moved = Dictionary(strip.moved.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            latest = targets.map { moved[$0.windowID] ?? $0 }
            let retried = await captureStrip(strip.moved, windows: windows, displays: content.displays, scale: scale)
            fresh.merge(retried.images) { _, new in new }
        }
        let leftovers = latest.filter { fresh[$0.windowID] == nil }
        // Capture per window the items whose strip capture failed or whose frame changed during the capture (log the
        // same count only once).
        if leftovers.count != lastFallbackCount {
            lastFallbackCount = leftovers.count
            if !leftovers.isEmpty {
                FrostLog.capture.notice(
                    "capturing \(leftovers.count) of \(targets.count) item(s) per window (strip capture unavailable for them)")
            }
        }
        for item in leftovers {
            guard let window = windows[item.windowID] else { continue }
            let config = SCStreamConfiguration()
            config.width = Int(item.frame.width * scale)
            config.height = Int(item.frame.height * scale)
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let filter = SCContentFilter(desktopIndependentWindow: window)
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                fresh[item.windowID] = image
            }
        }
        guard generation == startGeneration else { return }
        // Copy and classify off the main thread (a first round after opening the Frost Bar replaces every tile).
        let inputs = items.compactMap { item in
            fresh[item.windowID].map { image in
                (id: item.windowID, image: image,
                 previous: images[item.windowID] == nil ? nil : pixelFingerprints[item.windowID])
            }
        }
        let prepared = await Task.detached(priority: .userInitiated) {
            Dictionary(inputs.compactMap { input in
                autoreleasepool {
                    Self.prepareFresh(input.image, previous: input.previous).map { (input.id, $0) }
                }
            }, uniquingKeysWith: { a, _ in a })
        }.value
        guard generation == startGeneration else { return }
        finish(prepared, items: items, obtained: Set(fresh.keys), appearance: appearance, scale: scale)
    }

    /// Records what a capture round obtained: stores the changed images, holds back disk writes, prunes caches of
    /// windows that no longer exist. Shared by both backends.
    private func finish(_ prepared: [CGWindowID: FreshCapture], items: [MenuBarItem],
                        obtained: Set<CGWindowID>, appearance: MenuBarAppearance, scale: CGFloat) {
        var toSave: [(key: ItemImageCacheKey, value: DiskWrite)] = []
        let counts = Dictionary(items.compactMap(\.identity).map { ($0, 1) }, uniquingKeysWith: +)
        for item in items {
            guard let result = prepared[item.windowID] else {
                if obtained.contains(item.windowID) {
                    FrostLog.capture.notice("discarding a blank capture of item \(item.windowID)")
                }
                continue
            }
            // Pixel-identical to the existing capture: leave it as is.
            guard case .changed(let capture) = result else { continue }
            store(capture.image, tone: capture.tone, style: capture.style, template: capture.template, scale: scale,
                  for: item.windowID)
            pixelFingerprints[item.windowID] = capture.fingerprint
            stale.remove(item.windowID)
            guard let identity = item.identity, counts[identity] == 1 else { continue }
            let key = ItemImageCacheKey(identity: identity, appearance: appearance, scale: Int(scale))
            diskMisses.remove(key)
            let write = DiskWrite(image: capture.image, tone: capture.tone, style: capture.style)
            if let write = diskWrites.offer(write, for: key, now: .now) {
                toSave.append((key, write))
            }
        }
        // Held-back captures of items that stopped changing are written once their interval has passed.
        toSave += diskWrites.takeDue(now: .now)
        // Prune by the items that still exist in the system (not by the given items), so capturing a subset does not
        // clear other items' caches. Do not assign when nothing changed (the assignment itself notifies observers and
        // makes Frost Bar redraw).
        //
        // On macOS 27 the window list is *empty* — there are no status windows at all — so pruning by it would drop
        // every image on every round, right after capturing it. There, the items that exist are the ones the
        // Accessibility scan reports.
        let existing: Set<CGWindowID> = backend == .accessibility
            ? Set(itemFrames().keys)
            : Set(StatusWindowParser.currentWindows().map(\.windowID))
        if images.keys.contains(where: { !existing.contains($0) }) {
            images = images.filter { existing.contains($0.key) }
            tones = tones.filter { images[$0.key] != nil }
            styles = styles.filter { images[$0.key] != nil }
            templates = templates.filter { images[$0.key] != nil }
            sizes = sizes.filter { images[$0.key] != nil }
            pixelFingerprints = pixelFingerprints.filter { images[$0.key] != nil }
            stale = stale.filter { images[$0] != nil }
        }
        if let diskCache, !toSave.isEmpty {
            Task.detached(priority: .utility) { Self.write(toSave, to: diskCache) }
        }
        pruneIfDue()
    }

    /// Writes the held-back captures to the disk cache now (the Frost Bar closed, the layout editor stopped, Frost is
    /// quitting). `synchronously`: write before returning (when quitting); otherwise in the background.
    public func flushDiskCache(synchronously: Bool = false) {
        guard let diskCache else { return }
        let writes = diskWrites.takeAll(now: .now)
        guard !writes.isEmpty else { return }
        if synchronously {
            Self.write(writes, to: diskCache)
        } else {
            Task.detached(priority: .utility) { Self.write(writes, to: diskCache) }
        }
    }

    nonisolated private static func write(_ writes: [(key: ItemImageCacheKey, value: DiskWrite)],
                                          to diskCache: ItemImageDiskCache) {
        for (key, write) in writes {
            autoreleasepool {
                do {
                    try diskCache.save(write.image, tone: write.tone, style: write.style, for: key)
                } catch {
                    FrostLog.capture.error("could not write \(key.fileStem, privacy: .private) to the image cache: \(error, privacy: .public)")
                }
            }
        }
    }

    private func pruneIfDue() {
        guard let diskCache, pruneSchedule.runIfDue(now: .now) else { return }
        Task.detached(priority: .utility) { diskCache.prune() }
    }

    /// Captures one menu bar strip covering `targets` (on the scanned display; only these windows, transparent
    /// background) and crops each item by its frame. Items whose frame differs before and after the capture get no
    /// image; instead they are returned in `moved` with their post-capture frame (the caller can retry with it).
    /// macOS 27: one capture of the menu bar strip, then each item's glyph lifted out of it.
    ///
    /// Nothing here can be addressed per item: there are no status item windows to include in a filter, and the
    /// system reports a pushed-out item at the frame it had before it left. So the strip is captured from the display
    /// and cropped by the frames the caller passes (read from Accessibility), and a crop that turns out to be
    /// background only is *not* used — that item simply has no image and keeps its app icon, rather than showing a
    /// neighbour's icon or a piece of wallpaper.
    private func captureFromMenuBarStrip(_ items: [MenuBarItem]) async {
        let startGeneration = generation
        let targets = items.filter(\.isOnScreen)
        guard !targets.isEmpty,
              let content = await contentCache.content(),
              let display = content.displays.first(where: { $0.displayID == menuBarDisplayID() })
                ?? content.displays.first
        else { return }
        let scale = menuBarScale
        let captured = await captureMenuBarStrip(targets, display: display, scale: scale)
        guard generation == startGeneration else { return }
        let inputs = items.compactMap { item in
            captured[item.windowID].map { image in
                (id: item.windowID, image: image,
                 previous: images[item.windowID] == nil ? nil : pixelFingerprints[item.windowID])
            }
        }
        let prepared = await Task.detached(priority: .userInitiated) {
            Dictionary(inputs.compactMap { input in
                autoreleasepool {
                    Self.prepareFresh(input.image, previous: input.previous).map { (input.id, $0) }
                }
            }, uniquingKeysWith: { a, _ in a })
        }.value
        guard generation == startGeneration else { return }
        finish(prepared, items: items, obtained: Set(captured.keys), appearance: Self.currentAppearance,
                      scale: menuBarScale)
    }

    private func captureMenuBarStrip(_ targets: [MenuBarItem], display: SCDisplay, scale: CGFloat)
        async -> [CGWindowID: CGImage] {
        let bounds = CGDisplayBounds(menuBarDisplayID())
        guard let rect = StripCrop.stripRect(covering: targets.map(\.frame), display: bounds) else { return [:] }
        let before = itemFrames()
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.width = Int((rect.width * scale).rounded())
        config.height = Int((rect.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let strip: CGImage
        do {
            strip = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            FrostLog.capture.error("menu bar strip capture failed: \(error, privacy: .public)")
            return [:]
        }
        let after = itemFrames()
        let origin = CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY)
        let size = CGSize(width: strip.width, height: strip.height)
        var result: [CGWindowID: CGImage] = [:]
        var undrawn = 0
        let total = targets.count
        for item in targets where (before[item.windowID] ?? item.frame) == item.frame
            && (after[item.windowID] ?? item.frame) == item.frame {
            // The frame is what Accessibility reports, and an item the bar isn't drawing keeps reporting the frame it
            // had — which can overlap a neighbour that *is* drawn. A crop of that neighbour would be "drawn" and get
            // cached under this item's identity (also on disk), so the system is asked which element is at the point
            // first: it is the same hit test the mover makes before pressing (`AXExtrasReader.isItemAt`).
            guard let pid = item.pid, let identityKey = item.identityKey,
                  await Task.detached(operation: {
                      AXExtrasReader.isItemAt(CGPoint(x: item.frame.midX, y: item.frame.midY), pid: pid,
                                              identityKey: identityKey)
                  }).value else {
                undrawn += 1
                continue
            }
            guard let pixels = StripCrop.pixelRect(of: item.frame, stripOrigin: origin, scale: scale, imageSize: size),
                  let crop = strip.cropping(to: pixels), let copy = PixelCopy(crop) else { continue }
            let buffer = StripGlyphExtraction.Buffer(bytes: [UInt8](copy.bytes), width: crop.width, height: crop.height)
            guard let extracted = StripGlyphExtraction.extract(buffer),
                  StripGlyphExtraction.isItemDrawn(extracted),
                  let image = extracted.buffer.cgImage() else {
                undrawn += 1
                continue
            }
            result[item.windowID] = image
        }
        if undrawn > 0, undrawn != lastUndrawnCount {
            lastUndrawnCount = undrawn
            FrostLog.capture.notice("""
                \(undrawn, privacy: .public) of \(total, privacy: .public) item(s) the menu bar does not draw at \
                their reported frame; they keep their app icon
                """)
        } else if undrawn == 0 {
            lastUndrawnCount = 0
        }
        return result
    }

    private func captureStrip(_ targets: [MenuBarItem], windows: [CGWindowID: SCWindow], displays: [SCDisplay],
                              scale: CGFloat) async -> (images: [CGWindowID: CGImage], moved: [MenuBarItem]) {
        let displayID = menuBarDisplayID()
        let bounds = CGDisplayBounds(displayID)
        let included = targets.compactMap { windows[$0.windowID] }
        guard !included.isEmpty, let display = displays.first(where: { $0.displayID == displayID }),
              let rect = StripCrop.stripRect(covering: targets.map(\.frame), display: bounds)
        else { return ([:], []) }
        let ids = Set(targets.map(\.windowID))
        func currentFrames() -> [CGWindowID: CGRect] {
            Dictionary(StatusWindowParser.windows(withIDs: ids)
                .map { ($0.windowID, $0.frame) }, uniquingKeysWith: { a, _ in a })
        }
        let before = currentFrames()
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.width = Int((rect.width * scale).rounded())
        config.height = Int((rect.height * scale).rounded())
        config.showsCursor = false
        config.backgroundColor = .clear
        config.ignoreShadowsDisplay = true
        let filter = SCContentFilter(display: display, including: included)
        let strip: CGImage
        do {
            strip = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            FrostLog.capture.error("strip capture failed: \(error, privacy: .public)")
            return ([:], [])
        }
        let after = currentFrames()
        let origin = CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY)
        let size = CGSize(width: strip.width, height: strip.height)
        var result: [CGWindowID: CGImage] = [:]
        for item in targets where before[item.windowID] == item.frame && after[item.windowID] == item.frame {
            guard let pixels = StripCrop.pixelRect(of: item.frame, stripOrigin: origin, scale: scale, imageSize: size),
                  let crop = strip.cropping(to: pixels) else { continue }
            result[item.windowID] = crop
        }
        let moved = targets.compactMap { item -> MenuBarItem? in
            guard result[item.windowID] == nil, let frame = after[item.windowID], frame != item.frame else { return nil }
            return item.with(frame: frame)
        }
        return (result, moved)
    }

    private func store(_ image: CGImage, tone: GlyphTone, style: GlyphStyle, template: CGImage?, scale: CGFloat,
                       for id: CGWindowID) {
        images[id] = image
        tones[id] = tone
        styles[id] = style
        sizes[id] = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        templates[id] = template
    }

    /// The current menu bar appearance (part of the disk cache key): judged by the app's appearance, consistent with
    /// the in-memory cache's invalidation condition (`effectiveAppearance`).
    static var currentAppearance: MenuBarAppearance {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    /// Scale of the display hosting the scanned menu bar (not NSScreen.main: that is the screen with the
    /// key window).
    var menuBarScale: CGFloat {
        let displayID = menuBarDisplayID()
        return NSScreen.screens.first { $0.displayID == displayID }?.backingScaleFactor ?? 2
    }
}

/// A standalone copy of a capture (not referencing the strip capture's whole pixel buffer) and its pixel bytes, used
/// to compare whether two captures are identical. Copied in the original color space (no color conversion), so it
/// looks the same as a per-window capture.
struct PixelCopy: Sendable {
    let image: CGImage
    let bytes: Data

    init?(_ source: CGImage) {
        let width = source.width, height = source.height
        guard width > 0, height > 0 else { return nil }
        var space = source.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        if space.model != .rgb { space = CGColorSpaceCreateDeviceRGB() }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue),
              let data = context.data
        else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { return nil }
        self.image = image
        bytes = Data(bytes: data, count: context.bytesPerRow * height)
    }

    /// Whether any pixel is not fully transparent.
    var hasVisiblePixels: Bool { Self.hasVisiblePixels(bytes) }

    /// `bytes` are 32-bit little-endian premultiplied ARGB pixels (BGRA in memory, alpha in each pixel's last byte).
    static func hasVisiblePixels(_ bytes: Data) -> Bool {
        bytes.withUnsafeBytes { raw in
            var index = 3
            while index < raw.count {
                if raw[index] != 0 { return true }
                index += 4
            }
            return false
        }
    }
}
