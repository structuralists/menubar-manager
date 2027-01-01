import CoreGraphics
import Foundation
import Testing
@testable import FrostCore

@Suite struct AppIconDrawingTests {
    /// The box of every pixel a layer draws, or nil when it draws nothing.
    private func inkBounds(of image: CGImage) -> CGRect? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var box: CGRect?
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 0 {
                let pixel = CGRect(x: x, y: y, width: 1, height: 1)
                box = box?.union(pixel) ?? pixel
            }
        }
        return box
    }

    /// Every layer draws something, and keeps clear of the edges, where the system's rounded corners cut in.
    @Test func everyLayerDrawsInsideTheSafeArea() throws {
        let safe = CGRect(x: 0, y: 0, width: AppIconDrawing.canvas, height: AppIconDrawing.canvas)
            .insetBy(dx: 160, dy: 160)
        for layer in AppIconDrawing.layers {
            let image = try #require(AppIconDrawing.image(of: layer))
            let ink = try #require(inkBounds(of: image), "\(layer.name) draws nothing")
            #expect(safe.contains(ink), "\(layer.name) draws at \(ink)")
        }
    }

    /// Changing the drawing without running scripts/render-icon.sh fails here.
    @Test func theIconInTheRepositoryIsTheDrawing() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let icon = root.appendingPathComponent("Resources/AppIcon.icon")
        let json = try String(contentsOf: icon.appendingPathComponent("icon.json"), encoding: .utf8)
        #expect(json == AppIconDrawing.iconJSON)
        let images = try FileManager.default.contentsOfDirectory(atPath: icon.appendingPathComponent("Assets").path)
        #expect(Set(images) == Set(AppIconDrawing.layers.map { "\($0.name).png" }))
    }
}
