import Testing
import CoreGraphics
@testable import FrostCore

@Suite struct StripCropTests {
    let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    @Test func stripCoversAllItemsInDisplayLocalPoints() {
        let frames = [CGRect(x: 1115, y: 0, width: 49, height: 30), CGRect(x: 1328, y: 0, width: 110, height: 30)]
        #expect(StripCrop.stripRect(covering: frames, display: display)
                == CGRect(x: 1115, y: 0, width: 323, height: 30))
    }

    @Test func stripIsLocalToASecondaryDisplay() {
        let secondary = CGRect(x: 1728, y: -200, width: 1920, height: 1080)
        let frames = [CGRect(x: 2000.5, y: -200, width: 40, height: 24)]
        #expect(StripCrop.stripRect(covering: frames, display: secondary)
                == CGRect(x: 272, y: 0, width: 41, height: 24))
    }

    @Test func offscreenFramesAreIgnored() {
        #expect(StripCrop.stripRect(covering: [CGRect(x: -5000, y: 0, width: 40, height: 30)], display: display) == nil)
        let frames = [CGRect(x: -5000, y: 0, width: 40, height: 30), CGRect(x: 100, y: 0, width: 40, height: 30)]
        #expect(StripCrop.stripRect(covering: frames, display: display) == CGRect(x: 100, y: 0, width: 40, height: 30))
    }

    @Test func pixelRectMatchesPerWindowCaptureSize() {
        // Strip starts at x 1115, scale 2: FIWide (1328, 110 pt) → pixels (426, 0, 220, 60).
        let rect = StripCrop.pixelRect(of: CGRect(x: 1328, y: 0, width: 110, height: 30),
                                       stripOrigin: CGPoint(x: 1115, y: 0), scale: 2,
                                       imageSize: CGSize(width: 646, height: 60))
        #expect(rect == CGRect(x: 426, y: 0, width: 220, height: 60))
    }

    @Test func pixelRectOutsideTheImageIsRejected() {
        let size = CGSize(width: 646, height: 60)
        let origin = CGPoint(x: 1115, y: 0)
        #expect(StripCrop.pixelRect(of: CGRect(x: 1400, y: 0, width: 110, height: 30), stripOrigin: origin, scale: 2,
                                    imageSize: size) == nil)
        #expect(StripCrop.pixelRect(of: CGRect(x: 1100, y: 0, width: 40, height: 30), stripOrigin: origin, scale: 2,
                                    imageSize: size) == nil)
        #expect(StripCrop.pixelRect(of: CGRect(x: 1200, y: 0, width: 0, height: 30), stripOrigin: origin, scale: 2,
                                    imageSize: size) == nil)
    }
}
