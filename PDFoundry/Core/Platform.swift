import CoreGraphics
import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// The thin layer that lets the shared Core build for iOS and macOS. On iOS every helper is exactly the UIKit call the
// code made before this layer existed (same renderer format, scale and colour space); the macOS side gives the same
// result with AppKit and Core Graphics.

#if os(iOS)
typealias PlatformImage = UIImage
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
#else
typealias PlatformImage = NSImage
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
#endif

extension PlatformImage {
    /// The image as PNG bytes, at its full pixel size.
    nonisolated var pngBytes: Data? {
        #if os(iOS)
        pngData()
        #else
        guard let cgImageValue else { return nil }
        return NSBitmapImageRep(cgImage: cgImageValue).representation(using: .png, properties: [:])
        #endif
    }

    /// The image's pixels.
    nonisolated var cgImageValue: CGImage? {
        #if os(iOS)
        cgImage
        #else
        // A bitmap representation holds the full-size pixels; `cgImage(forProposedRect:)` could scale to points.
        // With several (1x and 2x), the one with the most pixels.
        let bitmaps = representations.compactMap { $0 as? NSBitmapImageRep }
        if let bitmap = bitmaps.max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }),
           let image = bitmap.cgImage {
            return image
        }
        return cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }

    #if os(iOS)
    /// An upright image of `cgImage` with `scale` pixels per point.
    nonisolated convenience init(cgImage: CGImage, scale: CGFloat) {
        self.init(cgImage: cgImage, scale: scale, orientation: .up)
    }

    /// Draws the image upright into `rect` of the current graphics context.
    nonisolated func platformDraw(in rect: CGRect) {
        draw(in: rect)
    }
    #else
    /// An image of `cgImage` with `scale` pixels per point.
    nonisolated convenience init(cgImage: CGImage, scale: CGFloat) {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        let size = CGSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        rep.size = size
        self.init(size: size)
        addRepresentation(rep)
    }

    /// An image decoded from `data` with `scale` pixels per point (UIKit's `UIImage(data:scale:)`).
    nonisolated convenience init?(data: Data, scale: CGFloat) {
        guard let rep = NSBitmapImageRep(data: data), let cgImage = rep.cgImage else { return nil }
        self.init(cgImage: cgImage, scale: scale)
    }

    /// Pixels per point, as UIKit's `UIImage.scale`.
    nonisolated var scale: CGFloat {
        guard size.width > 0, let cgImageValue else { return 1 }
        return CGFloat(cgImageValue.width) / size.width
    }

    /// Draws the image upright into `rect` of the current graphics context, which is flipped like UIKit's (origin
    /// top left), as `ImageRenderer` and `withGraphicsContext` make it.
    nonisolated func platformDraw(in rect: CGRect) {
        draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    #endif
}

/// Draws a picture in memory, with UIKit's coordinates: origin top left, sizes in points.
nonisolated enum ImageRenderer {
    /// An image of `size` points at `scale` pixels per point. `opaque` images have no alpha channel.
    static func image(size: CGSize, scale: CGFloat, opaque: Bool, _ draw: (CGContext) -> Void) -> PlatformImage {
        #if os(iOS)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            draw(context.cgContext)
        }
        #else
        let width = max(1, Int((size.width * scale).rounded(.up))), height = max(1, Int((size.height * scale).rounded(.up)))
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)
        else {
            assertionFailure("ImageRenderer: no bitmap context for \(width)x\(height)")
            return NSImage(size: size)
        }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        withGraphicsContext(context) { draw(context) }
        guard let cgImage = context.makeImage() else {
            assertionFailure("ImageRenderer: the bitmap context made no image")
            return NSImage(size: size)
        }
        return NSImage(cgImage: cgImage, scale: scale)
        #endif
    }
}

extension NSValue {
    /// A boxed rectangle (`NSValue(cgRect:)` on iOS, `NSValue(rect:)` on macOS), as Core Graphics dictionaries take it.
    nonisolated static func platformRect(_ rect: CGRect) -> NSValue {
        #if os(iOS)
        NSValue(cgRect: rect)
        #else
        NSValue(rect: rect)
        #endif
    }
}

/// The system clipboard.
enum PlatformPasteboard {
    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

/// Makes `ctx` the current graphics context while `draw` runs, so UIKit or AppKit drawing (`setFill`, text and image
/// drawing) goes into it. On macOS the context counts as flipped (origin top left), as UIKit assumes.
nonisolated func withGraphicsContext(_ ctx: CGContext, _ draw: () -> Void) {
    #if os(iOS)
    UIGraphicsPushContext(ctx)
    draw()
    UIGraphicsPopContext()
    #else
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    #endif
}
