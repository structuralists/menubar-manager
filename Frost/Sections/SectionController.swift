import AppKit
import FrostCore
import Observation

/// Manages the app's own status items, left to right: a pair of dividers at the end of Always Hidden, a pair at the
/// end of Hidden, and the icon.
///
/// Both sections are hidden, except while the layout editor is open or an icon is moved: the dividers of a section take a
/// bounded width (`BoundedDivider`), and the icons that no longer fit leave the bar. While `isEditing`, the dividers show
/// as thin vertical lines.
@Observable
@MainActor
final class SectionController {
    private(set) var isEditing = false
    /// Set by AppModel; used for navigation callbacks (Settings, Frost Bar).
    @ObservationIgnored weak var model: AppModel?

    @ObservationIgnored private let permissions: PermissionsService
    @ObservationIgnored private let scanner: MenuBarItemScanner

    @ObservationIgnored private var iconItem: NSStatusItem?
    @ObservationIgnored private var iconImageView: NSImageView?
    /// A dot on the Frost icon while an update found by a scheduled check awaits the user (`UpdateController`).
    @ObservationIgnored private var updateBadge: NSView?
    @ObservationIgnored private var hidden: DividerItem?
    @ObservationIgnored private var alwaysHidden: DividerItem?

    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    /// The display (active menu bar) the Frost icon's real window was last on.
    @ObservationIgnored private var iconDisplayID: CGDirectDisplayID?
    @ObservationIgnored private var screenParametersObserver: NSObjectProtocol?
    @ObservationIgnored private var displayRescanTask: Task<Void, Never>?
    /// The display setup last rescanned for: screen parameter notifications that don't change it (the Dock changing
    /// size) are ignored (`DisplayConfiguration`).
    @ObservationIgnored private var displayConfiguration: DisplayConfiguration?

    init(permissions: PermissionsService, scanner: MenuBarItemScanner) {
        self.permissions = permissions
        self.scanner = scanner
    }

    // MARK: - Installation

    let iconName = OwnItemNames.icon
    let hiddenName = OwnItemNames.hiddenDivider
    let alwaysHiddenName = OwnItemNames.alwaysHiddenDivider

    /// Symbol configuration for the snowflake: same size and weight as system menu bar glyphs (Wi-Fi, Control Center).
    static let iconSymbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)

    func install() {
        guard iconItem == nil else { return }
        // A new item takes the first free slot of the trailing area, and a later item goes to its right, so the order
        // "Always Hidden, Hidden, icon" is created from the left. Never call removeStatusItem on quit: it deletes the
        // saved position.
        alwaysHidden = DividerItem(autosaveName: alwaysHiddenName)
        hidden = DividerItem(autosaveName: hiddenName)
        let icon = makeIcon()
        iconItem = icon
        if let window = icon.button?.window {
            // When the active menu bar moves to another display, the real window moves with it: rescan right away
            // (both the frames in `items` and their display changed).
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let screen = self.iconWindow?.screen else { return }
                    let id = screen.displayID ?? 0
                    // Also fires when the status item is created (no screen -> main display): only record real
                    // display changes.
                    defer { self.iconDisplayID = id }
                    guard let previous = self.iconDisplayID, previous != id else { return }
                    FrostLog.sections.notice(
                        "the Menubar Manager icon moved from display \(previous) to \(id) (active menu bar changed); rescanning")
                    // The bounded dividers are sized from the display they are on: moving the active menu bar to a
                    // smaller display would leave them above its half-display bound, where the system ignores the
                    // width and collapsing hides nothing.
                    self.updateDividerWidthsForDisplay()
                    self.scanner.scheduleRescan(after: .milliseconds(100))
                }
            }
        }

        displayConfiguration = .current
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let current = DisplayConfiguration.current
                guard current != self.displayConfiguration else { return }
                self.displayConfiguration = current
                self.rescanAfterDisplayChange()
            }
        }

        resetDividerWidths()
        applyLengths()
        settleAndRescan()
        trackUpdateReminder()
        // Items created under a fresh name land in the system's first free slot (on a busy bar: behind the overflow
        // chevron), so they are put where they belong. Needs Accessibility, which is also what the section model and the
        // layout editor need.
        schedulePlacement()
    }

    // MARK: - Placing the app's own items

    @ObservationIgnored private var placementTask: Task<Void, Never>?

    private func schedulePlacement() {
        guard placementTask == nil, !hasPlacedOwnItems else { return }
        // Placement needs Accessibility, which the user may grant later (onboarding asks for it): watch for the grant
        // instead of giving up, or the snowflake and the dividers would stay in the slots a fresh item lands in —
        // behind the overflow chevron on a busy bar — until the next launch.
        observeAccessibilityForPlacement()
        placementTask = Task { [weak self] in
            attempts: for (attempt, delay) in Self.placementRetryDelays.enumerated() {
                var entries = self?.knownEntries()
                var placed = await self?.placeOwnItemsWhenPossible()
                guard let self else { return }
                // Placement only counts as done when the items really ended up where they belong (read back from
                // Accessibility). A failed attempt is usually transient — the user's mouse was down, another move was
                // running, the layout editor was open — so it is retried a couple of times instead of leaving the
                // snowflake in the slot a fresh item lands in (behind the overflow chevron on a busy bar).
                let deadline = ContinuousClock.now + delay
                while placed != true {
                    // On a first launch the items have no entries until macOS writes the order table: try again as soon
                    // as there is a new one, not only after the delay.
                    while entries == self.knownEntries() {
                        guard ContinuousClock.now < deadline, !Task.isCancelled else { break }
                        try? await Task.sleep(for: .milliseconds(500))
                        await self.scanner.refreshItems()
                    }
                    guard entries != self.knownEntries(), !Task.isCancelled else { break }
                    FrostLog.sections.notice("order table: new entries; placing the items again")
                    entries = self.knownEntries()
                    placed = await self.placeOwnItemsWhenPossible()
                }
                if placed == true {
                    self.hasPlacedOwnItems = true
                    break attempts
                }
                if Task.isCancelled { break }
                FrostLog.sections.notice("placement attempt \(attempt + 1, privacy: .public) did not take; trying again")
            }
            self?.placementTask = nil
        }
    }

    /// The entries of the order table that placing the items can use: their own, and those of icons to put them beside.
    private func knownEntries() -> Set<String> {
        let table = MenuBarOrderTable.read() ?? [:]
        return Set(ownItems().compactMap { MenuBarOrderTable.ownKey(autosaveName: $0.autosaveName, in: table) })
            .union(OrderTableNames.shared.known.values)
    }

    /// Whether Frost's own items have been placed this launch (`placeOwnItems`). Until then, keeping relaunched icons
    /// in their sections waits (`NewItemPlacer`): the placement itself checks them first, against the dividers where
    /// the previous run left them.
    @ObservationIgnored private(set) var hasPlacedOwnItems = false

    /// Frost's own items, for reading which band the bar has an icon in
    /// (`ArrangedSectionKeeper`).
    var accessibilityDividers: ArrangedSectionKeeper.Dividers? {
        guard let hiddenPair = hidden?.companionName,
              let alwaysHiddenPair = alwaysHidden?.companionName else { return nil }
        return ArrangedSectionKeeper.Dividers(alwaysHidden: ownID(alwaysHiddenName),
                                              alwaysHiddenPair: ownID(alwaysHiddenPair),
                                              hidden: ownID(hiddenName), hiddenPair: ownID(hiddenPair),
                                              icon: ownID(iconName))
    }

    /// Re-runs placement when the Accessibility permission arrives (no-op once they are placed).
    private func observeAccessibilityForPlacement() {
        guard !hasPlacedOwnItems else { return }
        withObservationTracking {
            _ = permissions.accessibility
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.permissions.accessibility { self.schedulePlacement() }
                self.observeAccessibilityForPlacement()
            }
        }
    }

    /// macOS puts a freshly created status item in the first free slot of the trailing area. On a bar with a handful of
    /// icons that slot is the leftmost one; on a busy bar it is behind the overflow chevron, where the user can't reach it
    /// at all. So the app puts its own items into place, which needs Accessibility to read the bar.
    @discardableResult
    private func placeOwnItemsWhenPossible() async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        while !permissions.canManageItems {
            guard clock.now < deadline, !Task.isCancelled else {
                FrostLog.sections.notice("""
                    not placing Menubar Manager's own items yet: Accessibility is not granted (placement runs when it arrives), \
                    so the snowflake and the dividers stay where the system put them
                    """)
                return false
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return await placeOwnItems()
    }

    /// Places Frost's own items; returns whether they are where they belong (a false return is retried).
    private func placeOwnItems() async -> Bool {
        guard let model, iconItem != nil, !isEditing else { return false }
        // A collapsed divider is a very wide window: its center is nowhere near the slot the user sees, and the
        // items it pushed out are only readable with stale frames. Place with everything narrow, restore afterwards.
        hidden?.mode = .narrow
        alwaysHidden?.mode = .narrow
        defer { applyLengths() }

        // Place the snowflake immediately left of the system items, then align the narrow divider pairs with
        // the user's sections.
        let iconPlaced = await placeOwnItem(named: iconName, followedBy: .left(of: .trailingSystemItem), in: model)
        let boundariesPlaced = await alignAccessibilityBoundaries()
        await scanner.refreshItems()
        return iconPlaced && boundariesPlaced
    }

    /// Places each bounded pair at the boundary of the user's arrangement, with everything narrow. Merely
    /// consuming space at the far left can overflow arbitrary icons without hiding the requested section.
    ///
    /// Icons the system re-added elsewhere (a relaunch) are first moved back into their arranged sections
    /// (`NewItemPlacer.restoreRelaunchedItemsWhileRevealed`), against the dividers where they still are, so the
    /// alignment below sees a bar that matches the arrangement. The anchors also ignore icons left of the Always Hidden
    /// pair (`ArrangedSectionKeeper.hiddenAlignmentAnchor`): an icon left out there (a new app's, or one whose restore
    /// failed) would otherwise drag the Hidden divider to the far left and reveal the whole Hidden section.
    @discardableResult
    func alignAccessibilityBoundaries() async -> Bool {
        guard let model, !model.mover.isBusy,
              let hiddenName2 = hidden?.companionName, let alwaysHiddenName2 = alwaysHidden?.companionName
        else { return false }
        return await revealingForMove {
            if !isEditing { await model.newItems.restoreRelaunchedItemsWhileRevealed() }
            await scanner.refreshItems()
            let own = ownItems()
            let iconX = own.first { $0.autosaveName == iconName }?.frame.minX ?? .greatestFiniteMagnitude
            let pairX = own.first { $0.autosaveName == alwaysHiddenName2 }?.frame.maxX ?? -.greatestFiniteMagnitude
            let visible = ArrangedSectionKeeper.hiddenAlignmentAnchor(in: model.layout, afterX: pairX, beforeX: iconX)
            let h = await placeOwnItem(named: hiddenName, followedBy: .item(visible?.windowID ?? ownID(iconName)), in: model)
            let hp = await placeOwnItem(named: hiddenName2, followedBy: .right(ofOwnItem: hiddenName), in: model)
            await scanner.refreshItems()
            let firstHidden = model.layout[.hidden, default: []].first?.windowID ?? ownID(hiddenName)
            let a = await placeOwnItem(named: alwaysHiddenName, followedBy: .item(firstHidden), in: model)
            let ap = await placeOwnItem(named: alwaysHiddenName2, followedBy: .right(ofOwnItem: alwaysHiddenName), in: model)
            return h && hp && a && ap
        }
    }

    /// What a placed item must end up next to.
    private indirect enum PlacementAnchor {
        case item(CGWindowID)
        /// Immediately left of the trailing system items (the clock, the Control Center button).
        case trailingSystemItem
        /// Immediately right of one of Frost's own items.
        case right(ofOwnItem: String)

        /// Immediately left of the leftmost of `kind`.
        static func left(of kind: PlacementAnchor) -> PlacementAnchor { kind }
    }

    /// Puts one of the app's own status items beside its anchor through the order table, trying up to
    /// `placementAttempts` times, and returns whether it got there.
    @discardableResult
    private func placeOwnItem(named name: String, followedBy anchor: PlacementAnchor, in model: AppModel) async -> Bool {
        for attempt in 1...Self.placementAttempts {
            await scanner.refreshItems()
            guard ownItems().contains(where: { $0.autosaveName == name }) else { return false }
            guard let target = placementTarget(of: anchor) else {
                FrostLog.sections.notice("not placing \(name, privacy: .public): its anchor is unknown")
                return false
            }
            if placementIsSatisfied(itemID: ownID(name), anchor: anchor) {
                FrostLog.sections.notice("\(name, privacy: .public) is already in place")
                return true
            }
            guard let landed = await placeByTable(named: name, anchor: anchor) else { return false }
            FrostLog.sections.notice("""
                placing \(name, privacy: .public): asked for x \(Int(target), privacy: .public), landed at \
                \(Int(landed), privacy: .public) (attempt \(attempt, privacy: .public))
                """)
        }
        if placementIsSatisfied(itemID: ownID(name), anchor: anchor) { return true }
        await model.mover.checkOrderIsApplied()
        return false
    }

    /// Writes the order table and returns where the item is afterwards; nil when nothing was written.
    private func placeByTable(named name: String, anchor: PlacementAnchor) async -> CGFloat? {
        guard let table = MenuBarOrderTable.read(), let id = placementTargetID(of: anchor),
              let itemKey = MenuBarOrderTable.ownKey(autosaveName: name, in: table) else {
            FrostLog.sections.notice("order table: can't read it, or \(name, privacy: .public) is not in it")
            return nil
        }
        let ownName = ownItems().first { ownID($0.autosaveName) == id }?.autosaveName
        var targetKey = ownName.flatMap { MenuBarOrderTable.ownKey(autosaveName: $0, in: table) }
        if case .trailingSystemItem = anchor { targetKey = "module:BentoBox-0" }
        if targetKey == nil, let item = scanner.items.first(where: { $0.windowID == id }) {
            targetKey = OrderTableNames.shared.entry(of: item, among: scanner.items, in: table)
        }
        let side: MenuBarOrderTable.Side = if case .right = anchor { .right } else { .left }
        let wrote = targetKey.map { MenuBarOrderTable.place(itemKey, side, of: $0) } ?? false
        FrostLog.sections.notice("""
            order table: \(itemKey, privacy: .public) \(String(describing: side), privacy: .public) of \
            \(targetKey ?? "unknown target", privacy: .public), written: \(wrote, privacy: .public)
            """)
        guard wrote else { return nil }
        try? await Task.sleep(for: .milliseconds(400))
        await scanner.refreshItems()
        return ownItems().first { $0.autosaveName == name }?.frame.midX
    }

    static let placementAttempts = 3
    /// After each failed placement. The icon a divider goes beside can be one whose entry isn't known until macOS writes
    /// the order table, about ten seconds after an icon appears (`OrderTableNames`). So the last tries come after that.
    static let placementRetryDelays: [Duration] = [.seconds(5), .seconds(5), .seconds(15), .seconds(15), .zero]

    private func ownID(_ name: String) -> CGWindowID { AXMenuBarInventory.ownWindowID(autosaveName: name) }

    private func placementTargetID(of anchor: PlacementAnchor) -> CGWindowID? {
        switch anchor {
        case .item(let id): return id
        case .right(let name): return ownID(name)
        case .trailingSystemItem: return trailingSystemAnchor()?.windowID
        }
    }

    /// Where the item has to go, for the log; nil when its anchor isn't in the bar.
    private func placementTarget(of anchor: PlacementAnchor) -> CGFloat? {
        switch anchor {
        case .item(let id): return scanner.items.first { $0.windowID == id }?.frame.minX
        case .right(let name): return ownItems().first { $0.autosaveName == name }?.frame.maxX
        case .trailingSystemItem: return trailingSystemAnchor()?.frame.minX
        }
    }

    /// Whether the item ended up against its anchor, on the side it belongs (`OwnItemPlacement`).
    private func placementIsSatisfied(itemID: CGWindowID, anchor: PlacementAnchor) -> Bool {
        guard let nextID = placementTargetID(of: anchor),
              let item = scanner.items.first(where: { $0.windowID == itemID }),
              let anchorItem = scanner.items.first(where: { $0.windowID == nextID })
        else { return false }
        let side: OwnItemPlacement.Side = switch anchor {
        case .right: .right
        case .trailingSystemItem, .item: .left
        }
        return OwnItemPlacement.isSatisfied(item: item.frame, anchor: anchorItem.frame, side: side)
    }

    /// The item the snowflake belongs immediately left of (`SystemItemAnchor`).
    private func trailingSystemAnchor() -> MenuBarItem? {
        let ownIDs = Set(ownItems().map { ownID($0.autosaveName) })
        let display = scanner.menuBarDisplay?.frame ?? CGDisplayBounds(CGMainDisplayID())
        return SystemItemAnchor.trailingAnchor(among: scanner.items, own: ownIDs, displayBounds: display)
    }

    /// Frost's own status items with their current frames (`AXMenuBarInventory.OwnItem`), for the scanner.
    func ownItems() -> [AXMenuBarInventory.OwnItem] {
        var result: [AXMenuBarInventory.OwnItem] = []
        if let frame = iconItem?.button?.window.map({ ScreenCoordinates.cgRect(fromAppKit: $0.frame) }) {
            result.append(AXMenuBarInventory.OwnItem(autosaveName: iconName, frame: frame))
        }
        if let frame = hidden?.cgFrame { result.append(.init(autosaveName: hiddenName, frame: frame)) }
        if let frame = alwaysHidden?.cgFrame { result.append(.init(autosaveName: alwaysHiddenName, frame: frame)) }
        for divider in [hidden, alwaysHidden].compactMap({ $0 }) {
            if let name = divider.companionName, let frame = divider.companion?.cgFrame {
                result.append(.init(autosaveName: name, frame: frame))
            }
        }
        return result
    }

    /// Unsupported macOS (`AppModel.isMenuBarSupported`): only the snowflake, whose clicks show its menu with the
    /// notice. The dividers are not created, so
    /// the menu bar stays as the system arranges it.
    func installNoticeOnly() {
        guard iconItem == nil else { return }
        isManagingMenuBar = false
        iconItem = makeIcon()
        trackUpdateReminder()
    }

    /// Whether Frost manages the menu bar (dividers, sections, the Frost Bar); false on an unsupported macOS
    /// (`installNoticeOnly`).
    @ObservationIgnored private(set) var isManagingMenuBar = true

    /// The snowflake status item, with its own image view and the update badge.
    private func makeIcon() -> NSStatusItem {
        let icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        icon.autosaveName = iconName
        icon.isVisible = true
        if let button = icon.button {
            button.setAccessibilityLabel("Menubar Manager")
            button.target = self
            button.action = #selector(iconClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            // NSButton doesn't expose its internal image view; add our own to control symbol size and centering.
            let imageView = NSImageView()
            imageView.image = NSImage(systemSymbolName: "menubar.arrow.down.rectangle", accessibilityDescription: "Menubar Manager")
            // The status bar button configures a `button.image` symbol to the menu bar glyph size, but not our own
            // image view: unconfigured, the snowflake looks noticeably smaller and thinner than neighboring Wi-Fi or
            // third-party icons. (SF Symbols are template images and follow the menu bar's appearance.)
            imageView.symbolConfiguration = Self.iconSymbolConfiguration
            imageView.imageScaling = .scaleNone
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.setAccessibilityElement(false)
            button.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                imageView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            ])
            iconImageView = imageView
            let badge = NSView()
            badge.wantsLayer = true
            badge.layer?.cornerRadius = Self.updateBadgeSize / 2
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.isHidden = true
            badge.setAccessibilityElement(false)
            button.addSubview(badge)
            NSLayoutConstraint.activate([
                badge.widthAnchor.constraint(equalToConstant: Self.updateBadgeSize),
                badge.heightAnchor.constraint(equalToConstant: Self.updateBadgeSize),
                badge.centerXAnchor.constraint(equalTo: imageView.trailingAnchor),
                badge.centerYAnchor.constraint(equalTo: imageView.topAnchor, constant: 1),
            ])
            updateBadge = badge
        }
        return icon
    }

    // MARK: - Update reminder

    static let updateBadgeSize: CGFloat = 6

    /// Shows the update badge (and says so to VoiceOver) while `UpdateController.pendingUpdateVersion` is set.
    private func trackUpdateReminder() {
        let pending = withObservationTracking {
            model?.updates.pendingUpdateVersion != nil
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.trackUpdateReminder() }
        }
        updateBadge?.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        updateBadge?.isHidden = !pending
        iconItem?.button?.setAccessibilityLabel(pending
            ? String(localized: "Menubar Manager, update available",
                     comment: "Accessibility label of the Menubar Manager menu bar icon while an update is waiting to be installed")
            : "Menubar Manager")
    }

    // MARK: - Control item windows

    /// The IDs of the icon and of each section's divider, derived from their names; nil until every own item has a window.
    var controlWindows: FrostControlWindows? {
        guard ownItems().count == Self.ownItemCount else { return nil }
        return FrostControlWindows(icon: ownID(iconName), hiddenSeparator: ownID(hiddenName),
                                   alwaysHiddenSeparator: ownID(alwaysHiddenName))
    }

    /// The icon and two pairs of dividers.
    private static let ownItemCount = 5

    /// CG frame of the icon's real window (the scanner uses it to find the display with the active menu bar).
    var iconFrame: CGRect? { iconWindow.map { ScreenCoordinates.cgRect(fromAppKit: $0.frame) } }

    /// The status bar window holding the Frost icon button (the Frost Bar positions itself by it and checks whether a
    /// click landed on the icon).
    ///
    /// Multiple displays: this is the **real** window, always on the display with the active menu bar (it moves to
    /// whichever display's menu bar the user clicks or focuses; other displays show replicas). Clicking the icon on
    /// another display first moves the real window there, then the click reaches it, so the bar opens under the clicked
    /// icon.
    var iconWindow: NSWindow? { iconItem?.button?.window }

    // MARK: - State

    func beginEditing() {
        isEditing = true
        applyLengths()
        settleAndRescan()
    }

    /// Ends editing and collapses. If a move transaction is in progress, the caller (LayoutEditorModel) should await it first.
    func endEditing() {
        model?.rememberAccessibilityOrder()
        isEditing = false
        applyLengths()
        settleAndRescan()
    }

    /// Runs `body` with every item drawn (all dividers narrow) and restores the section state afterwards.
    ///
    /// A hidden item keeps reporting the frame it had before it left the bar, so the order can only be read and checked
    /// while everything is drawn.
    func revealingForMove<T>(_ body: () async throws -> T) async rethrows -> T {
        guard !isRevealedForMove else { return try await body() }
        isRevealedForMove = true
        await applyAccessibilityLengthsAndWait()
        scanner.rescan()
        do {
            let result = try await body()
            await endRevealForMove()
            return result
        } catch {
            await endRevealForMove()
            throw error
        }
    }

    /// Puts the dividers back to the section state after a move that needed everything drawn.
    private func endRevealForMove() async {
        model?.rememberAccessibilityOrder()
        isRevealedForMove = false
        await applyAccessibilityLengthsAndWait()
        scanner.rescan()
    }

    /// Observe the actual length change from its pre-change frames, without the general settle wait's minimum
    /// delay. Already-narrow editing/placement needs no geometry wait. This is pacing only: callers still have
    /// to observe the resulting order after a move.
    private func applyAccessibilityLengthsAndWait() async {
        let baseline = statusFrames()
        let lengths = [hidden?.item.length, alwaysHidden?.item.length]
        applyLengths()
        guard lengths != [hidden?.item.length, alwaysHidden?.item.length] else { return }
        _ = await waitForFastSettle(baseline: baseline, timeout: .milliseconds(500))
    }

    /// Whether the dividers are currently held narrow for a move (`revealingForMove`).
    @ObservationIgnored private var isRevealedForMove = false
    /// Since when every section has been shown (nil: one is hidden).
    @ObservationIgnored private(set) var everythingShownSince: ContinuousClock.Instant?
    var usesLiveAccessibilityOrder: Bool { isEditing || isRevealedForMove }

    private func applyLengths() {
        guard let hidden, let alwaysHidden else { return }
        everythingShownSince = usesLiveAccessibilityOrder ? everythingShownSince ?? .now : nil
        if isRevealedForMove {
            hidden.mode = .narrow
            alwaysHidden.mode = .narrow
            return
        }
        hidden.collapseWidth = model?.arrangedLayout[.hidden, default: []].isEmpty == false ? hiddenCollapseWidth : 0
        alwaysHidden.collapseWidth = model?.arrangedLayout[.alwaysHidden, default: []].isEmpty == false ? alwaysHiddenCollapseWidth : 0
        // While the layout editor is open every item is drawn and the boundaries show as thin lines. That is not just
        // cosmetic: an item the bar isn't drawing keeps reporting the frame it had before it left, so the neighbours a
        // drop is resolved against are only true while everything is drawn.
        hidden.mode = isEditing ? .line : .collapsed
        alwaysHidden.mode = isEditing ? .line : .collapsed
    }

    // MARK: - How much of the bar the dividers take

    /// Width of the Hidden divider when its section is collapsed: how many icons leave the bar (see
    /// `BoundedDivider`: wider means fewer icons drawn, never "this exact icon is hidden").
    @ObservationIgnored private var hiddenCollapseWidth: CGFloat = 0
    /// The same for the Always Hidden divider.
    @ObservationIgnored private var alwaysHiddenCollapseWidth: CGFloat = 0

    /// Sizes the dividers for the display they are on now.
    private func updateDividerWidthsForDisplay() {
        guard hidden != nil else { return }
        resetDividerWidths()
        applyLengths()
    }

    /// The widths of the collapsed dividers, from the display they are on.
    private func resetDividerWidths() {
        let width = BoundedDivider.collapseWidth(displayWidth: menuBarWidth) ?? BoundedDivider.minimumUsefulWidth
        hiddenCollapseWidth = width
        alwaysHiddenCollapseWidth = width
    }

    // MARK: - Waiting to settle

    /// Polls the CG frames of Frost's control item windows every 50 ms until two polls match (min 100 ms, timeout 500 ms).
    /// Measured: a length change applies after 55-61 ms and settles after 108-118 ms. To avoid declaring it settled
    /// before the change applies, the snapshot must also differ from the pre-change baseline before 250 ms. Only Frost's
    /// own windows are checked: other apps' icons may keep changing (width follows content), so "two matching polls"
    /// might never happen; items pushed around update in the same layout pass as the separators.
    func waitForSettle(baseline: [CGWindowID: CGRect]? = nil) async {
        let clock = ContinuousClock()
        let start = clock.now
        let baseline = baseline ?? statusFrames()
        var previous: [CGWindowID: CGRect]?
        while clock.now - start < .milliseconds(500) {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            let current = statusFrames()
            let elapsed = clock.now - start
            if elapsed >= .milliseconds(100), current == previous,
               current != baseline || elapsed >= .milliseconds(250) {
                return
            }
            previous = current
        }
    }

    /// Fast settle detection: polls the control item frames about every 16 ms and returns true once the change has
    /// applied (differs from `baseline`) and two polls match (`SettleDetector`), with no minimum wait; returns false if
    /// not confirmed within `timeout`. Frames are also checked around captures (`ItemImageCapturer` recaptures items
    /// that are still moving).
    func waitForFastSettle(baseline: [CGWindowID: CGRect], timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var detector = SettleDetector(baseline: baseline)
        while clock.now < deadline {
            do { try await Task.sleep(for: Self.fastSettlePoll) } catch { return false }
            if detector.observe(statusFrames()) { return true }
        }
        FrostLog.sections.error("the menu bar did not settle within \(timeout, privacy: .public) after changing sections")
        return false
    }

    static let fastSettlePoll: Duration = .milliseconds(16)

    /// Width of the menu bar Frost manages, for the widths of the dividers.
    private var menuBarWidth: CGFloat {
        if let width = iconItem?.button?.window?.screen?.frame.width, width > 0 { return width }
        if let width = scanner.menuBarDisplay?.frame.width, width > 0 { return width }
        return CGDisplayBounds(CGMainDisplayID()).width
    }

    /// CG frames of the app's own status items, read from AppKit.
    private func statusFrames() -> [CGWindowID: CGRect] {
        Dictionary(uniqueKeysWithValues: ownItems().map { (ownID($0.autosaveName), $0.frame) })
    }

    /// After a state change, waits to settle and then rescans so `scanner.items` (and `AppModel.layout`) reflect the
    /// new positions.
    private func settleAndRescan() {
        let baseline = statusFrames()
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            await self?.waitForSettle(baseline: baseline)
            guard !Task.isCancelled, let self else { return }
            self.scanner.rescan()
        }
    }

    // MARK: - Frost icon

    @objc private func iconClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            FrostLog.sections.notice("Menubar Manager icon action ignored: it came with no current event")
            return
        }
        // Unsupported macOS: every click shows the menu with the notice; nothing toggles.
        guard isManagingMenuBar else {
            showMenu()
            return
        }
        // MenuBarAgent can redeliver an action without the held modifier flags: include the keys held now.
        let flags = event.modifierFlags.union(NSEvent.modifierFlags)
        let isContextClick = event.type == .rightMouseUp
            || (event.type == .leftMouseUp && flags.contains(.control))
        FrostLog.sections.debug("Menubar Manager icon action (event type \(event.type.rawValue, privacy: .public))")
        handleIconClick(context: isContextClick, option: flags.contains(.option))
    }

    /// Right-click / Control-click -> menu; click -> Frost Bar, with ⌥ including the Always Hidden section. Without
    /// Accessibility the Frost Bar says what it needs.
    private func handleIconClick(context: Bool, option: Bool) {
        model?.presence.userClickedFrostIcon()
        if context {
            showMenu()
            return
        }
        if isEditing {
            handleIconClickWhileEditing(option: option)
            return
        }
        model?.toggleFrostBar(option)
    }

    /// A plain click while the layout editor holds the menu bar (`IconClickWhileEditing`): ignored while the user works
    /// in the editor; otherwise the editor yields until its window is used again, and the click is handled once the
    /// menu bar has left editing.
    private func handleIconClickWhileEditing(option: Bool) {
        let editorIsKey = model?.isLayoutEditorWindowKey() ?? false
        switch IconClickWhileEditing.decide(editorWindowIsKey: editorIsKey) {
        case .ignore:
            FrostLog.sections.notice("Menubar Manager icon click ignored: the layout editor is in use (Settings is the key window)")
        case .yieldEditor:
            FrostLog.sections.notice("""
                Menubar Manager icon clicked while the layout editor holds the menu bar from a background Settings window; \
                pausing the editor until Settings is used again
                """)
            model?.yieldLayoutEditor()
            editorYieldTask?.cancel()
            editorYieldTask = Task { [weak self] in
                let deadline = ContinuousClock.now + IconClickWhileEditing.yieldTimeout
                while self?.isEditing == true {
                    guard ContinuousClock.now < deadline else {
                        FrostLog.sections.notice("""
                            Menubar Manager icon click dropped: the menu bar was still in editing state after \
                            \(IconClickWhileEditing.yieldTimeout, privacy: .public) (a move in progress?)
                            """)
                        return
                    }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
                self?.editorYieldTask = nil
                self?.handleIconClick(context: false, option: option)
            }
        }
    }

    @ObservationIgnored private var editorYieldTask: Task<Void, Never>?

    private func showMenu() {
        guard let iconItem, let button = iconItem.button else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        permissions.refresh()
        if !isManagingMenuBar {
            // Unsupported macOS: say so first (one disabled item, the explanation as its subtitle). Permissions don't
            // help here, so no Grant Access.
            let notice = NSMenuItem(title: RunningOS.title, action: nil, keyEquivalent: "")
            notice.subtitle = RunningOS.detail
            notice.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            notice.isEnabled = false
            menu.addItem(notice)
            menu.addItem(.separator())
        } else if !permissions.canManageItems {
            // A reminder for users who chose "Not Now": the Frost Bar and the layout editor need Accessibility.
            let grant = NSMenuItem(
                title: String(localized: "Grant Access…", comment: "Menubar Manager icon context menu item shown without Accessibility"),
                action: #selector(grantAccessibility), keyEquivalent: "")
            grant.target = self
            grant.image = NSImage(systemSymbolName: "accessibility", accessibilityDescription: nil)
            grant.toolTip = String(localized: "The Icon Bar needs the Accessibility permission.")
            menu.addItem(grant)
            menu.addItem(.separator())
        }
        if isManagingMenuBar, model?.mover.isOrderIgnored == true {
            let notice = NSMenuItem(
                title: String(localized: "Icons Can’t Be Moved", comment: "Title of a notice in the Menubar Manager icon's menu"),
                action: nil, keyEquivalent: "")
            notice.subtitle = String(localized: "macOS isn’t applying changes to the menu bar. Log out and back in to fix this.",
                                     comment: "Shown when macOS ignores every move of a menu bar icon: layout editor error toast, and explanation in the icon's menu")
            notice.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            notice.isEnabled = false
            menu.addItem(notice)
            menu.addItem(.separator())
        }
        let settings = NSMenuItem(
            title: String(localized: "Settings…", comment: "Menubar Manager icon context menu item"),
            action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        // Every item gets its own symbol so the titles line up (the system adds one automatically only to some
        // standard items, and only for some languages).
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settings)
        let update: NSMenuItem
        if model?.updates.pendingUpdateVersion != nil {
            // A scheduled check found an update (gentle reminder): this brings its window to the front.
            update = NSMenuItem(
                title: String(localized: "Update Available…",
                              comment: "Menubar Manager icon context menu item shown when an update is waiting to be installed"),
                action: #selector(checkForUpdates), keyEquivalent: "")
            update.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
        } else {
            update = NSMenuItem(
                title: String(localized: "Check for Updates…", comment: "Menubar Manager icon context menu item"),
                action: #selector(checkForUpdates), keyEquivalent: "")
            update.isEnabled = model?.updates.canCheckForUpdates ?? false
            update.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        }
        update.target = self
        if model?.updates.isAvailable == true { menu.addItem(update) }
        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: String(localized: "Quit Menubar Manager", comment: "Menubar Manager icon context menu item"),
            action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        menu.addItem(quit)
        iconItem.menu = menu
        button.performClick(nil)
        iconItem.menu = nil
    }

    @objc private func openSettings() { model?.openSettings() }

    @objc private func grantAccessibility() { permissions.requestAccessibility() }

    /// "Check for Updates…" brings Settings → About forward first, so its "Last checked" row is in view next to
    /// Sparkle's window when the check ends; "Update Available…" (the reminder) just brings the update window back.
    @objc private func checkForUpdates() {
        guard let model else { return }
        guard model.updates.pendingUpdateVersion == nil else {
            model.updates.checkForUpdates()
            return
        }
        model.openSettings(tab: .about)
        // On the next turn of the run loop, once the Settings window is ordered front: Sparkle's window opens above it.
        Task { @MainActor in model.updates.checkForUpdates() }
    }

    // MARK: - Displays

    /// A display was connected, disconnected or rearranged. The new display's menu bar is laid out shortly after the
    /// notification, so rescan now and again a little later.
    private func rescanAfterDisplayChange() {
        updateDividerWidthsForDisplay()
        scanner.rescan()
        displayRescanTask?.cancel()
        displayRescanTask = Task { [weak self] in
            for delay: Duration in [.milliseconds(300), .seconds(1)] {
                do { try await Task.sleep(for: delay) } catch { return }
                self?.scanner.rescan()
            }
        }
        FrostLog.sections.notice("display configuration changed (\(NSScreen.screens.count) display(s)); rescanning")
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

/// The dividers at one section boundary: a status item and its companion beside it.
@MainActor
private final class DividerItem {
    enum Mode: Equatable {
        /// `collapseWidth` wide: the section's icons no longer fit in the bar.
        case collapsed
        /// As narrow as a slot gets, and invisible.
        case narrow
        /// As narrow, with a thin vertical line (the layout editor).
        case line
    }

    let item: NSStatusItem
    let companion: DividerItem?
    let companionName: String?
    var mode: Mode? {
        didSet {
            companion?.mode = mode
            if mode != oldValue { apply() }
        }
    }

    /// How wide this divider is when its section is collapsed (`BoundedDivider`). A change on an already collapsed divider
    /// is applied too: the display can change while the sections are collapsed.
    var collapseWidth = BoundedDivider.narrowWidth {
        didSet {
            companion?.collapseWidth = collapseWidth
            if mode == .collapsed, collapseWidth != oldValue { apply() }
        }
    }

    init(autosaveName: String, paired: Bool = true) {
        companionName = paired ? autosaveName + OwnItemNames.pairSuffix : nil
        companion = companionName.map { DividerItem(autosaveName: $0, paired: false) }
        item = NSStatusBar.system.statusItem(withLength: BoundedDivider.narrowWidth)
        item.autosaveName = autosaveName
        item.isVisible = true
        if let button = item.button {
            button.setAccessibilityLabel(
                String(localized: "Menubar Manager Separator", comment: "Accessibility label of Menubar Manager's section separator status items"))
            (button.cell as? NSButtonCell)?.highlightsBy = []
        }
    }

    /// The button window's frame in CG coordinates.
    var cgFrame: CGRect? {
        item.button?.window.map { ScreenCoordinates.cgRect(fromAppKit: $0.frame) }
    }

    private func apply() {
        guard let mode, let button = item.button else { return }
        button.image = mode == .line ? Self.lineImage : nil
        // Enabled with the line, or it is drawn in the faded disabled color; with no action, clicks do nothing.
        button.isEnabled = mode == .line
        item.length = mode == .collapsed ? collapseWidth : BoundedDivider.narrowWidth
    }

    /// 1 pt x 14 pt rounded vertical line whose color follows the appearance (`secondaryLabelColor`).
    static let lineImage: NSImage = {
        let image = NSImage(size: NSSize(width: 1, height: 14), flipped: false) { rect in
            NSColor.secondaryLabelColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 0.5, yRadius: 0.5).fill()
            return true
        }
        image.isTemplate = false
        return image
    }()
}
