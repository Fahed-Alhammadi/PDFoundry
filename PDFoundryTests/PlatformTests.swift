import CoreGraphics
import ImageIO
import Testing
@testable import PDFoundry

/// The thin platform layer (`Core/Platform.swift`) must give the same pictures and colours on iOS and macOS.
struct PlatformTests {
    /// The pixels of `image` as RGBA, rows top to bottom.
    private func rgba(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }

    @Test func pngRoundTripKeepsSizeAndAlpha() throws {
        let scale: CGFloat = 2
        // Left half transparent, right half opaque.
        let image = ImageRenderer.image(size: CGSize(width: 10, height: 6), scale: scale, opaque: false) { context in
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 5, y: 0, width: 5, height: 6))
        }
        let png = try #require(image.pngBytes)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 20)
        #expect(decoded.height == 12)
        let pixels = rgba(decoded)
        // Point (0, 0) is the first pixel; point (9, 5) is the last one.
        #expect(pixels[3] == 0)
        let last: Int = (decoded.width * decoded.height - 1) * 4
        #expect(pixels[last + 3] == 255)
        // The image itself reports the same pixels.
        let cgImage = try #require(image.cgImageValue)
        #expect(cgImage.width == 20 && cgImage.height == 12)
        let again = PlatformImage(cgImage: cgImage, scale: scale)
        #expect(abs(again.size.width - 10) < 0.001 && abs(again.size.height - 6) < 0.001)
    }

    @Test func rendererOriginIsTopLeft() throws {
        let image = ImageRenderer.image(size: CGSize(width: 10, height: 10), scale: 1, opaque: false) { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 1))
        }
        let cgImage = try #require(image.cgImageValue)
        #expect(cgImage.width == 10 && cgImage.height == 10)
        let pixels = rgba(cgImage)
        let bottomRow: Int = 9 * 10 * 4
        #expect(pixels[0] > 200)
        #expect(pixels[1] < 30)
        #expect(pixels[2] < 30)
        #expect(pixels[3] == 255)
        #expect(pixels[bottomRow + 3] == 0)
    }

    @Test func colorComponentsMatch() throws {
        let color = PlatformColor(red: 0.886, green: 0.318, blue: 0.106, alpha: 1)
        let srgb = try #require(color.cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil))
        let components = try #require(srgb.components)
        #expect(components.count == 4)
        #expect(abs(components[0] - 0.886) < 0.002)
        #expect(abs(components[1] - 0.318) < 0.002)
        #expect(abs(components[2] - 0.106) < 0.002)
        #expect(abs(components[3] - 1) < 0.002)
    }
}
