import CoreGraphics
import Foundation
import UIKit

// Small helpers over UIKit that Core uses for images, colours and drawing. Each is exactly the UIKit call (same
// renderer format, scale and colour space).

typealias PlatformImage = UIImage
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont

extension PlatformImage {
    /// The image as PNG bytes, at its full pixel size.
    nonisolated var pngBytes: Data? {
        pngData()
    }

    /// The image's pixels.
    nonisolated var cgImageValue: CGImage? {
        cgImage
    }

    /// An upright image of `cgImage` with `scale` pixels per point.
    nonisolated convenience init(cgImage: CGImage, scale: CGFloat) {
        self.init(cgImage: cgImage, scale: scale, orientation: .up)
    }

    /// Draws the image upright into `rect` of the current graphics context.
    nonisolated func platformDraw(in rect: CGRect) {
        draw(in: rect)
    }
}

/// Draws a picture in memory, with UIKit's coordinates: origin top left, sizes in points.
nonisolated enum ImageRenderer {
    /// An image of `size` points at `scale` pixels per point. `opaque` images have no alpha channel.
    static func image(size: CGSize, scale: CGFloat, opaque: Bool, _ draw: (CGContext) -> Void) -> PlatformImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            draw(context.cgContext)
        }
    }
}

extension NSValue {
    /// A boxed rectangle (`NSValue(cgRect:)`), as Core Graphics dictionaries take it.
    nonisolated static func platformRect(_ rect: CGRect) -> NSValue {
        NSValue(cgRect: rect)
    }
}

/// The system clipboard.
enum PlatformPasteboard {
    static func copy(_ text: String) {
        UIPasteboard.general.string = text
    }
}

/// Makes `ctx` the current graphics context while `draw` runs, so UIKit drawing (`setFill`, text and image
/// drawing) goes into it.
nonisolated func withGraphicsContext(_ ctx: CGContext, _ draw: () -> Void) {
    UIGraphicsPushContext(ctx)
    draw()
    UIGraphicsPopContext()
}
