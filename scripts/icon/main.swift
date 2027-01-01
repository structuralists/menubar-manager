// Writes an Icon Composer file from AppIconDrawing: icon.json and one image per layer.
// Run through scripts/render-icon.sh, which compiles this with that drawing.
//
//   render-icon <path/to/AppIcon.icon>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: render-icon <AppIcon.icon>\n".utf8))
    exit(2)
}
let icon = URL(fileURLWithPath: CommandLine.arguments[1])
let assets = icon.appendingPathComponent("Assets")
// Start the assets over, so no image from an earlier drawing is left behind.
try? FileManager.default.removeItem(at: assets)
try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)

for layer in AppIconDrawing.layers {
    let output = assets.appendingPathComponent("\(layer.name).png")
    guard let image = AppIconDrawing.image(of: layer),
          let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fatalError("couldn't draw \(layer.name)") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("couldn't write \(output.path)") }
}
try AppIconDrawing.iconJSON.write(to: icon.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
print("Drew \(icon.path)")
