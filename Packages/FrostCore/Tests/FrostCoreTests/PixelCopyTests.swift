import CoreGraphics
import Foundation
import Testing
@testable import FrostCore

@Suite struct PixelCopyVisibilityTests {
    private static func image(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(context)
        return context.makeImage()!
    }

    /// A capture of a window caught mid-move (or not drawn yet) is fully transparent: it must not replace a tile's
    /// image (the tile would go blank).
    @Test func fullyTransparentCapturesHaveNoVisiblePixels() throws {
        let blank = Self.image(width: 8, height: 4) { _ in }
        #expect(try #require(PixelCopy(blank)).hasVisiblePixels == false)
    }

    @Test func aSingleVisiblePixelCounts() throws {
        let dot = Self.image(width: 8, height: 4) { context in
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.2))
            context.fill(CGRect(x: 7, y: 3, width: 1, height: 1))
        }
        #expect(try #require(PixelCopy(dot)).hasVisiblePixels)
    }

    @Test func alphaIsTheLastByteOfEachPixel() {
        #expect(PixelCopy.hasVisiblePixels(Data([255, 255, 255, 0, 255, 255, 255, 0])) == false)
        #expect(PixelCopy.hasVisiblePixels(Data([0, 0, 0, 0, 0, 0, 0, 1])))
    }

    @Test func fingerprintMatchesIdenticalPixelsAndDistinguishesChangesAndShape() throws {
        let a = try #require(PixelCopy(Self.image(width: 4, height: 2) { context in
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
        }))
        let same = try #require(PixelCopy(Self.image(width: 4, height: 2) { context in
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
        }))
        let differentColor = try #require(PixelCopy(Self.image(width: 4, height: 2) { context in
            context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
        }))
        let differentShape = try #require(PixelCopy(Self.image(width: 2, height: 4) { context in
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 4))
        }))
        #expect(ItemImageCapturer.PixelFingerprint(a) == ItemImageCapturer.PixelFingerprint(same))
        #expect(ItemImageCapturer.PixelFingerprint(a) != ItemImageCapturer.PixelFingerprint(differentColor))
        #expect(ItemImageCapturer.PixelFingerprint(a) != ItemImageCapturer.PixelFingerprint(differentShape))
    }
}

@Suite struct PixelCopyTests {
    func image(width: Int, height: Int, fill: CGColor) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(fill)
        ctx.fill(CGRect(x: 1, y: 1, width: width - 2, height: height - 2))
        return ctx.makeImage()!
    }

    @Test func identicalImagesHaveIdenticalBytes() {
        let a = PixelCopy(image(width: 8, height: 6, fill: CGColor(red: 1, green: 1, blue: 1, alpha: 1)))
        let b = PixelCopy(image(width: 8, height: 6, fill: CGColor(red: 1, green: 1, blue: 1, alpha: 1)))
        #expect(a != nil && a?.bytes == b?.bytes)
    }

    @Test func differentImagesDiffer() {
        let a = PixelCopy(image(width: 8, height: 6, fill: CGColor(red: 1, green: 1, blue: 1, alpha: 1)))
        let b = PixelCopy(image(width: 8, height: 6, fill: CGColor(red: 0, green: 0, blue: 0, alpha: 1)))
        #expect(a?.bytes != b?.bytes)
    }

    @Test func cropsBecomeStandaloneImagesWithTheirOwnPixels() throws {
        let strip = image(width: 40, height: 6, fill: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        let crop = try #require(strip.cropping(to: CGRect(x: 10, y: 0, width: 8, height: 6)))
        let copy = try #require(PixelCopy(crop))
        #expect(copy.image.width == 8 && copy.image.height == 6)
        #expect(copy.bytes.count == 8 * 6 * 4)
        // The transparent border is preserved (the alpha channel is copied as is).
        #expect(GlyphPixels(copy.image)?.opaque == 8 * 4)
    }
}
