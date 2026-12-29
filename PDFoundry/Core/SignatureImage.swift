import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Turns a picture of a signature (a photo or a scan) into a transparent PNG like a drawn one.
///
/// The steps match the Android and desktop apps (spec 2026-12-16 "Signature from an image"): decode with the EXIF
/// orientation applied, downscale to at most 1600 px, lay see-through pixels on white, take the paper level as the 90th
/// percentile of luminance, fade pixels near the paper to transparent with a soft ramp (faint results below alpha 32 dropped), undo the paper's tint, then trim to the ink plus a margin.
nonisolated enum SignatureImage {
    /// The longer side of a picked image, in pixels, after downscaling (never upscaled).
    static let maxSide = 1600
    /// Saved signatures are loaded at this scale (`SignatureStore`), so a picked one is handed over at it too.
    static let scale: CGFloat = 3
    /// Alpha below this after the ramp becomes 0, so faint shading of the paper is not kept.
    static let minimumAlpha: Double = 32

    /// RGBA, 8 bits a channel, straight (not premultiplied) alpha, rows top to bottom.
    struct Bitmap: Equatable, Sendable {
        var width: Int
        var height: Int
        var pixels: [UInt8]

        init(width: Int, height: Int, pixels: [UInt8]) {
            precondition(pixels.count == width * height * 4, "RGBA buffer size does not match")
            self.width = width
            self.height = height
            self.pixels = pixels
        }

        func alpha(x: Int, y: Int) -> UInt8 { pixels[(y * width + x) * 4 + 3] }

        func pixel(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            let i = (y * width + x) * 4
            return (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
        }
    }

    // MARK: Pure steps

    /// Every pixel laid on white and opaque (channel * alpha + 255 * (1 - alpha)), before anything is measured: the
    /// see-through parts of a picture are paper, whatever colour is stored in them.
    private static func onWhite(_ pixels: [UInt8]) -> [UInt8] {
        var out = pixels
        for p in stride(from: 0, to: out.count, by: 4) where out[p + 3] < 255 {
            let alpha = Int(out[p + 3])
            // Rounded to the nearest whole number.
            for c in 0..<3 { out[p + c] = UInt8((Int(out[p + c]) * alpha + 255 * (255 - alpha) + 127) / 255) }
            out[p + 3] = 255
        }
        return out
    }

    /// Ink kept, paper made transparent. The same size as `bitmap`.
    static func removeBackground(_ bitmap: Bitmap) -> Bitmap {
        let count = bitmap.width * bitmap.height
        guard count > 0 else { return bitmap }
        let source = onWhite(bitmap.pixels)

        // Paper level: the 90th percentile of luminance over all pixels, at least 140.
        var histogram = [Int](repeating: 0, count: 256)
        for i in 0..<count {
            histogram[Int(luminance(source, at: i * 4).rounded())] += 1
        }
        let target = Int((Double(count) * 0.9).rounded(.up))
        var level = 255, seen = 0
        for value in 0..<256 {
            seen += histogram[value]
            if seen >= target {
                level = value
                break
            }
        }
        let paper = Double(max(level, 140))

        var out = [UInt8](repeating: 0, count: source.count)
        for i in 0..<count {
            let p = i * 4
            let darkness = paper - luminance(source, at: p)
            let ramp: Double = darkness <= 18 ? 0 : darkness >= 60 ? 1 : (darkness - 18) / 42
            let alpha = (ramp * 255).rounded()
            // Faint shading (uneven light on the paper) is dropped rather than kept as a pale haze.
            guard alpha >= minimumAlpha else { continue }
            for c in 0..<3 {
                out[p + c] = UInt8(min(255, (Double(source[p + c]) * 255 / paper).rounded()))
            }
            out[p + 3] = UInt8(alpha)
        }
        return Bitmap(width: bitmap.width, height: bitmap.height, pixels: out)
    }

    /// Cropped to the pixels whose alpha is above `threshold`, plus `margin` pixels on each side (kept inside the
    /// image). Nil when no pixel is above the threshold.
    static func trim(_ bitmap: Bitmap, alphaAbove threshold: UInt8, margin: Int) -> Bitmap? {
        var minX = bitmap.width, minY = bitmap.height, maxX = -1, maxY = -1
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width where bitmap.alpha(x: x, y: y) > threshold {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        minX = max(0, minX - margin)
        minY = max(0, minY - margin)
        maxX = min(bitmap.width - 1, maxX + margin)
        maxY = min(bitmap.height - 1, maxY + margin)
        if minX == 0, minY == 0, maxX == bitmap.width - 1, maxY == bitmap.height - 1 { return bitmap }

        let width = maxX - minX + 1, height = maxY - minY + 1
        var out = [UInt8]()
        out.reserveCapacity(width * height * 4)
        for y in minY...maxY {
            let start = (y * bitmap.width + minX) * 4
            out.append(contentsOf: bitmap.pixels[start..<(start + width * 4)])
        }
        return Bitmap(width: width, height: height, pixels: out)
    }

    /// The whole cleanup. On: background removed, trimmed to alpha > 8 plus 6 px. Off: only fully transparent
    /// borders are trimmed. Nil when nothing is left.
    static func process(_ bitmap: Bitmap, removeBackground remove: Bool) -> Bitmap? {
        remove
            ? trim(removeBackground(bitmap), alphaAbove: 8, margin: 6)
            : trim(bitmap, alphaAbove: 0, margin: 0)
    }

    private static func luminance(_ pixels: [UInt8], at p: Int) -> Double {
        0.299 * Double(pixels[p]) + 0.587 * Double(pixels[p + 1]) + 0.114 * Double(pixels[p + 2])
    }

    // MARK: Decoding and encoding

    /// The picture in `data` (any format ImageIO reads), upright and at most `maxSide` pixels on its longer side.
    static func decode(_ data: Data, maxSide: Int = maxSide) -> Bitmap? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 {
            // The thumbnail applies the EXIF orientation and scales smoothly without decoding a huge photo in full.
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maxSide, max(width, height)),
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return bitmap(from: PlatformImage(cgImage: image, scale: 1), maxSide: maxSide)
            }
        }
        guard let image = PlatformImage(data: data) else { return nil }
        return bitmap(from: image, maxSide: maxSide)
    }

    /// `image` drawn upright (its orientation applied) into an RGBA bitmap, at most `maxSide` pixels on its longer
    /// side. Never enlarged.
    static func bitmap(from image: PlatformImage, maxSide: Int = maxSide) -> Bitmap? {
        let pixelWidth = image.size.width * image.scale, pixelHeight = image.size.height * image.scale
        guard pixelWidth >= 1, pixelHeight >= 1 else { return nil }
        let factor = min(1, CGFloat(maxSide) / max(pixelWidth, pixelHeight))
        let width = max(1, Int((pixelWidth * factor).rounded())), height = max(1, Int((pixelHeight * factor).rounded()))

        var premultiplied = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = premultiplied.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            // UIKit draws top-down and applies the image's orientation.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            withGraphicsContext(context) {
                image.platformDraw(in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return true
        }
        guard drawn else { return nil }

        // Straight alpha, so the cleanup sees the real colours of soft edges.
        for p in stride(from: 0, to: premultiplied.count, by: 4) {
            let alpha = Int(premultiplied[p + 3])
            guard alpha > 0, alpha < 255 else { continue }
            for c in 0..<3 {
                premultiplied[p + c] = UInt8(min(255, (Int(premultiplied[p + c]) * 255 + alpha / 2) / alpha))
            }
        }
        return Bitmap(width: width, height: height, pixels: premultiplied)
    }

    /// An image of `bitmap` at the scale saved signatures use.
    static func image(from bitmap: Bitmap, scale: CGFloat = scale) -> PlatformImage? {
        guard let provider = CGDataProvider(data: Data(bitmap.pixels) as CFData),
              let cgImage = CGImage(width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: bitmap.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return PlatformImage(cgImage: cgImage, scale: scale)
    }
}
