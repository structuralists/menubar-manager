import CoreGraphics

/// Where the pointer goes for a forwarded click.
public enum CursorPlacement {
    /// Before a forwarded click: the point to move the pointer to (the item's centre), or nil when it is already
    /// there (within `tolerance`).
    public static func restingPoint(forClickOn itemFrame: CGRect, cursor: CGPoint?,
                                    tolerance: CGFloat = 0.5) -> CGPoint? {
        let centre = CGPoint(x: itemFrame.midX, y: itemFrame.midY)
        guard let cursor else { return centre }
        return isNear(cursor, centre, tolerance: tolerance) ? nil : centre
    }

    static func isNear(_ a: CGPoint, _ b: CGPoint, tolerance: CGFloat) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
    }
}
