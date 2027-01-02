import CoreGraphics

/// How wide Frost's own dividers are.
///
/// macOS drops a very wide status item from the bar, so hiding uses items of a **bounded** width: the trailing area is
/// right-aligned, a wide own item consumes its width there, and the items that no longer fit leave the bar (the system
/// may offer an overflow chevron).
///
/// Each boundary uses a pair, placed together immediately after its configured section. A single wide item at
/// the far left merely consumes capacity and can leave configured Hidden icons visible. Pair requests stay below
/// the per-item width limit; requested widths and negative AX hits never certify physical absence.
public enum BoundedDivider {
    /// The width a divider takes when its section is collapsed.
    ///
    /// `displayWidth / 2 - 32` is the measured limit with a safety margin (1728 pt display: 832 pt); the absolute cap
    /// keeps the request well inside the measured safe range on very wide displays. nil when the display is too
    /// narrow for a divider to consume a useful part of the bar — the caller then keeps the divider narrow and tells
    /// the user instead of pretending to hide something.
    public static func collapseWidth(displayWidth: CGFloat) -> CGFloat? {
        let width = min(absoluteCap, displayWidth / 2 - margin)
        return width >= minimumUsefulWidth ? width : nil
    }

    /// The narrowest a divider gets, also the thin vertical line the layout editor shows. A status item has no smaller
    /// slot, and narrowing its window further makes AppKit's frame disagree with the item in the menu bar.
    public static let narrowWidth: CGFloat = 8

    public static let absoluteCap: CGFloat = 600
    static let margin: CGFloat = 32
    public static let minimumUsefulWidth: CGFloat = 200

    /// Whether a divider of `width` is expected to leave the bar as it is (nothing hidden). Used to keep the
    /// language honest: a collapse the system ignores must not be reported as "hidden".
    public static func isEffective(width: CGFloat, displayWidth: CGFloat) -> Bool {
        width >= minimumUsefulWidth && width < displayWidth / 2
    }
}
