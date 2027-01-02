import Testing
@testable import FrostCore

@Suite struct PermissionCapabilitiesTests {
    let none = PermissionCapabilities(accessibility: false, screenRecording: false)
    let accessibilityOnly = PermissionCapabilities(accessibility: true, screenRecording: false)
    let screenRecordingOnly = PermissionCapabilities(accessibility: false, screenRecording: true)
    let all = PermissionCapabilities(accessibility: true, screenRecording: true)

    @Test func accessibilityAloneManagesItems() {
        #expect(accessibilityOnly.canManageItems)
        #expect(!accessibilityOnly.canCaptureImages)
        #expect(accessibilityOnly.suggestsScreenRecording)
    }

    @Test func screenRecordingAloneOnlyCaptures() {
        #expect(!screenRecordingOnly.canManageItems)
        #expect(screenRecordingOnly.canCaptureImages)
        // The Frost Bar isn't available, so there are no tiles to improve yet.
        #expect(!screenRecordingOnly.suggestsScreenRecording)
    }

    @Test func everythingGranted() {
        #expect(all.canManageItems && all.canCaptureImages)
        #expect(!all.suggestsScreenRecording)
    }

    @Test func nothingGranted() {
        #expect(!none.canManageItems && !none.canCaptureImages)
        #expect(!none.suggestsScreenRecording)
    }
}
