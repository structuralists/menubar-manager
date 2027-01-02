/// What Frost can do with the permissions it has. Accessibility is what hiding icons, the Frost Bar, the layout editor
/// and every move need (owners, identities, clicks); Screen Recording is an
/// optional upgrade that only adds real images of the icons (captures and their disk cache).
/// Without it, tiles show the owning app's icon.
public struct PermissionCapabilities: Equatable, Sendable {
    public var accessibility: Bool
    public var screenRecording: Bool
    public init(accessibility: Bool, screenRecording: Bool) {
        self.accessibility = accessibility
        self.screenRecording = screenRecording
    }

    /// The Frost Bar, the layout editor, moving icons (also new-item placement and section memory), click forwarding.
    public var canManageItems: Bool { accessibility }

    /// Capturing images of icons (and reading / writing their disk cache).
    public var canCaptureImages: Bool { screenRecording }

    /// Everything works but icons are shown as app-icon tiles: suggest granting Screen Recording for real images.
    public var suggestsScreenRecording: Bool { canManageItems && !canCaptureImages }
}
