import CoreGraphics

/// Window IDs of Frost's own three status items.
public struct FrostControlWindows: Hashable, Sendable {
    public let icon: CGWindowID
    public let hiddenSeparator: CGWindowID
    public let alwaysHiddenSeparator: CGWindowID

    public init(icon: CGWindowID, hiddenSeparator: CGWindowID, alwaysHiddenSeparator: CGWindowID) {
        self.icon = icon
        self.hiddenSeparator = hiddenSeparator
        self.alwaysHiddenSeparator = alwaysHiddenSeparator
    }

    public var all: Set<CGWindowID> { [icon, hiddenSeparator, alwaysHiddenSeparator] }
}

public typealias MenuBarLayout = [MenuBarSection: [MenuBarItem]]
