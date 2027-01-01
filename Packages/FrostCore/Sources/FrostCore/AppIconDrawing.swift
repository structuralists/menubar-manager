import CoreGraphics
import Foundation

/// Draws the app icon's artwork: white shapes on a clear background, one image per layer of the Icon Composer file.
/// `scripts/render-icon.sh` turns them into `Resources/AppIcon.icon`, and the system adds the background, the rounded
/// shape and the glass.
///
/// The icon is what the app does: a menu bar, and under it the bar with the hidden icons.
public enum AppIconDrawing {
    /// The side of the square canvas, in pixels. Icon Composer's canvas for a Mac icon.
    public static let canvas: CGFloat = 1024

    /// The background gradient as sRGB components.
    static let gradientTop: [CGFloat] = [0.47, 0.43, 0.93]
    static let gradientBottom: [CGFloat] = [0.20, 0.15, 0.52]

    /// One layer of the icon: a name for its image, and a routine that draws it in white on a clear, canvas-sized
    /// context with y pointing up.
    public struct Layer: Sendable {
        public let name: String
        public let draw: @Sendable (CGContext) -> Void
    }

    /// The layers, front first, as Icon Composer lists them.
    public static let layers = [
        Layer(name: "hidden-icons", draw: drawHiddenIcons),
        Layer(name: "menu-bar", draw: drawMenuBar),
    ]

    private static let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)

    private static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    @Sendable private static func drawMenuBar(_ context: CGContext) {
        context.setFillColor(white)
        context.addPath(roundedRect(CGRect(x: 184, y: 682, width: 656, height: 130), radius: 65))
        context.fillPath()
    }

    /// The bar, with three icons cut out of it: a circle, a square and a triangle.
    @Sendable private static func drawHiddenIcons(_ context: CGContext) {
        context.setFillColor(white)
        context.addPath(roundedRect(CGRect(x: 184, y: 270, width: 656, height: 300), radius: 96))
        context.fillPath()
        context.setBlendMode(.clear)
        let middle: CGFloat = 420, half: CGFloat = 66
        context.fillEllipse(in: CGRect(x: 332 - half, y: middle - half, width: 2 * half, height: 2 * half))
        context.addPath(roundedRect(CGRect(x: 512 - 60, y: middle - 60, width: 120, height: 120), radius: 26))
        context.fillPath()
        context.setLineWidth(28)
        context.setLineJoin(.round)
        context.addLines(between: [
            CGPoint(x: 692, y: middle + 48), CGPoint(x: 692 + 54, y: middle - 46), CGPoint(x: 692 - 54, y: middle - 46),
        ])
        context.closePath()
        context.drawPath(using: .fillStroke)
        context.setBlendMode(.normal)
    }

    /// Draws one layer on a clear canvas.
    public static func image(of layer: Layer) -> CGImage? {
        let size = Int(canvas)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        layer.draw(context)
        return context.makeImage()
    }

    /// The Icon Composer file's `icon.json`, naming each layer's image as `<name>.png`.
    public static var iconJSON: String {
        func color(_ components: [CGFloat]) -> String {
            "srgb:" + (components + [1]).map { String(format: "%.5f", Double($0)) }.joined(separator: ",")
        }
        let layers = layers.map {
            """
                    {
                      "image-name" : "\($0.name).png",
                      "name" : "\($0.name)"
                    }
            """
        }.joined(separator: ",\n")
        return """
        {
          "fill" : {
            "linear-gradient" : [
              "\(color(gradientTop))",
              "\(color(gradientBottom))"
            ]
          },
          "groups" : [
            {
              "layers" : [
        \(layers)
              ],
              "shadow" : {
                "kind" : "neutral",
                "opacity" : 0.5
              },
              "translucency" : {
                "enabled" : false,
                "value" : 0.5
              }
            }
          ],
          "supported-platforms" : {
            "squares" : [
              "macOS"
            ]
          }
        }

        """
    }
}
