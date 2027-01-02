import CoreGraphics

/// An icon identity that is stable across launches and needs only Accessibility: the real owner's bundle ID + a key
/// derived from the item's AX attributes (`ItemIdentityKey`: its AX identifier, description or help, or its position
/// among the app's items as a last resort).
public struct ItemIdentity: Hashable, Codable, Sendable {
    public let bundleID: String
    public let key: String

    public init(bundleID: String, key: String) {
        self.bundleID = bundleID
        self.key = key
    }
}

public struct MenuBarItem: Identifiable, Hashable, Sendable {
    public let windowID: CGWindowID
    /// Global coordinates, top-left origin.
    public let frame: CGRect
    /// Whether its frame is on the managed display (`AXMenuBarInventory.isOnScreen`): not proof that it is drawn.
    public let isOnScreen: Bool
    /// The item's AX title, else its AX description; the autosave name of the app's own items.
    public let windowTitle: String
    /// The real owner resolved via Accessibility; nil if resolution failed.
    public let bundleID: String?
    public let pid: pid_t?
    /// The item's AX description, or its AX title when it has no description (text items): a display name.
    public let axDescription: String?
    /// The item's AX title: for a text item, the text it shows in the menu bar (may change at any time).
    public let axTitle: String?
    /// The item's AX identifier (system items have one, e.g. `com.apple.menuextra.clock`; most apps' items don't).
    public let axIdentifier: String?
    /// The identity key derived from the owner's AX children (`ItemIdentityKey`); nil while ownership is unresolved.
    public let identityKey: String?
    /// False for an icon listed from Frost's memory while the bar doesn't report it (`UnreportedItems`). Its frame is
    /// the last one seen, or a guess.
    public let isReported: Bool

    public init(windowID: CGWindowID, frame: CGRect, isOnScreen: Bool, windowTitle: String,
                bundleID: String?, pid: pid_t?, axDescription: String?, axTitle: String? = nil,
                axIdentifier: String? = nil, identityKey: String? = nil,
                isReported: Bool = true) {
        self.windowID = windowID
        self.frame = frame
        self.isOnScreen = isOnScreen
        self.windowTitle = windowTitle
        self.bundleID = bundleID
        self.pid = pid
        self.axDescription = axDescription
        self.axTitle = axTitle
        self.axIdentifier = axIdentifier
        self.identityKey = identityKey
        self.isReported = isReported
    }

    public var id: CGWindowID { windowID }

    /// The same item with a different frame (e.g. a position re-read right before capturing).
    public func with(frame: CGRect) -> MenuBarItem {
        with(frame: frame, isOnScreen: isOnScreen)
    }

    /// The same item with a different frame and on-screen state.
    public func with(frame: CGRect, isOnScreen: Bool) -> MenuBarItem {
        MenuBarItem(windowID: windowID, frame: frame, isOnScreen: isOnScreen, windowTitle: windowTitle,
                    bundleID: bundleID, pid: pid, axDescription: axDescription, axTitle: axTitle,
                    axIdentifier: axIdentifier, identityKey: identityKey,
                    isReported: isReported)
    }

    /// The stable identity (owner + AX-derived key); nil while the owner is unresolved.
    public var identity: ItemIdentity? {
        guard let bundleID, let identityKey else { return nil }
        return ItemIdentity(bundleID: bundleID, key: identityKey)
    }

    /// The clock, the Control Center button and the overflow chevron stay where macOS puts them (`SystemItemRules`).
    public var isMovable: Bool {
        !SystemItemRules.isFixed(bundleID: bundleID, axIdentifier: axIdentifier)
    }
}
