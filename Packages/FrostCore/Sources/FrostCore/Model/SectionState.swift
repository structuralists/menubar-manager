/// How far the menu bar is expanded (`SectionController` in the app layer applies it to the separators).
public enum SectionState: Int, Comparable, Sendable {
    /// Hidden and Always Hidden items are pushed off screen.
    case collapsed
    /// Hidden items are shown in the menu bar.
    case expanded
    /// Hidden and Always Hidden items are shown in the menu bar.
    case expandedAll

    public static func < (lhs: SectionState, rhs: SectionState) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A temporary expansion in progress (the Frost Bar's live refresh expands the menu bar under a freeze frame for a
/// fraction of a second, then restores it).
///
/// While it lasts, the menu bar's real state is the temporary one, but the user still sees (under the freeze frame)
/// the state from before it: state changes requested meanwhile are recorded, and the restore ends in `finalState` instead
/// of blindly going back to `prior`.
public struct TemporaryExpansion: Equatable, Sendable {
    /// The state before the temporary expansion.
    public let prior: SectionState
    /// The last state requested while the expansion lasted (nil = none).
    public private(set) var requested: SectionState?

    public init(prior: SectionState) {
        self.prior = prior
    }

    /// The state as the user knows it: what they last asked for, or the state before the expansion.
    public var userState: SectionState { requested ?? prior }

    /// The state the restore must end in.
    public var finalState: SectionState { userState }

    /// Records a state change requested while the expansion lasts.
    public mutating func request(_ state: SectionState) {
        requested = state
    }
}
