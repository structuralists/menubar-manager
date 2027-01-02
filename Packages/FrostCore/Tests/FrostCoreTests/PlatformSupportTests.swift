import Foundation
import Testing
@testable import FrostCore

@Suite struct PlatformSupportTests {
    private func version(_ major: Int, _ minor: Int = 0, _ patch: Int = 0) -> OperatingSystemVersion {
        OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
    }

    @Test func macOS27IsSupported() {
        #expect(PlatformSupport.isMenuBarSupported(osVersion: version(27)))
        #expect(PlatformSupport.isMenuBarSupported(osVersion: version(27, 1)))
        #expect(PlatformSupport.isMenuBarSupported(osVersion: version(27, 99, 9)))
    }

    /// A later major version may change the menu bar again: unsupported until measured.
    @Test func otherVersionsAreNotSupported() {
        #expect(!PlatformSupport.isMenuBarSupported(osVersion: version(28)))
        #expect(!PlatformSupport.isMenuBarSupported(osVersion: version(40)))
        #expect(!PlatformSupport.isMenuBarSupported(osVersion: version(26, 6, 2)))
    }

    /// The Debug-only test hook (`MENUBAR_MANAGER_TEST_UNSUPPORTED_OS=1`) makes a supported version behave like 28.
    @Test func simulatingAnUnsupportedVersion() {
        #expect(!PlatformSupport.isMenuBarSupported(osVersion: version(27), simulateUnsupported: true))
        #expect(PlatformSupport.isMenuBarSupported(osVersion: version(27), simulateUnsupported: false))
    }

    @Test func versionDescription() {
        #expect(PlatformSupport.describe(version(27)) == "27.0")
        #expect(PlatformSupport.describe(version(27, 1)) == "27.1")
        #expect(PlatformSupport.describe(version(27, 6, 2)) == "27.6.2")
    }

    @Test func systemProtectionOverrideStartsInMacOS27_3() {
        #expect(!PlatformSupport.usesSystemProtectionOverride(osVersion: version(26, 7, 1)))
        #expect(!PlatformSupport.usesSystemProtectionOverride(osVersion: version(27, 0)))
        #expect(!PlatformSupport.usesSystemProtectionOverride(osVersion: version(27, 2, 9)))
        #expect(PlatformSupport.usesSystemProtectionOverride(osVersion: version(27, 3)))
        #expect(PlatformSupport.usesSystemProtectionOverride(osVersion: version(27, 3, 1)))
        #expect(PlatformSupport.usesSystemProtectionOverride(osVersion: version(28, 0)))
    }
}
