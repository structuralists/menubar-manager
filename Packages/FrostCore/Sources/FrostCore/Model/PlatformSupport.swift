import Foundation

/// Which macOS versions the app manages the menu bar on. It relies on how a version of macOS lays the bar out, so on one
/// it was never measured on, it leaves the bar alone: only its icon, which says so, with updates still working so that a
/// release that supports it can arrive.
public enum PlatformSupport {
    public static let supportedMajorVersion = 27

    /// `simulateUnsupported`: the Debug-only test hook `MENUBAR_MANAGER_TEST_UNSUPPORTED_OS=1`, read by the app layer.
    public static func isMenuBarSupported(osVersion: OperatingSystemVersion, simulateUnsupported: Bool = false) -> Bool {
        !simulateUnsupported && osVersion.majorVersion == supportedMajorVersion
    }

    /// Whether `osVersion` splits third-party Accessibility grants into System Settings → Privacy & Security →
    /// System & App Protection Override (macOS 27.3+), where apps do not appear in the assistive-only Accessibility
    /// list and users can choose either per-app access ("Choose Apps") or global access ("Bypass System Protections").
    public static func usesSystemProtectionOverride(osVersion: OperatingSystemVersion) -> Bool {
        osVersion.majorVersion > 27 || (osVersion.majorVersion == 27 && osVersion.minorVersion >= 3)
    }

    /// "27.0", "27.2.1" (for the log; the patch version only when there is one).
    public static func describe(_ version: OperatingSystemVersion) -> String {
        var text = "\(version.majorVersion).\(version.minorVersion)"
        if version.patchVersion != 0 { text += ".\(version.patchVersion)" }
        return text
    }
}
