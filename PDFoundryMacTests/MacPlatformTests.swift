import CoreGraphics
import Testing
@testable import PDFoundry

/// The macOS side of `Core/Platform.swift` where the drawing goes through AppKit (flipped contexts, NSImage drawing).
/// The same code on iOS is UIKit's and is covered by the shared tests.
struct MacPlatformTests {
    /// White, with black ink in the top left quarter, at one pixel per point.
    private func inkTopLeft(width: CGFloat, height: CGFloat) -> PlatformImage {
        ImageRenderer.image(size: CGSize(width: width, height: height), scale: 1, opaque: false) { context in
            PlatformColor.white.setFill()
            CGRect(x: 0, y: 0, width: width, height: height).fill()
            PlatformColor.black.setFill()
            CGRect(x: 0, y: 0, width: width / 4, height: height / 4).fill()
        }
    }

    @Test func bitmapOfAnImageIsUpright() throws {
        let bitmap = try #require(SignatureImage.bitmap(from: inkTopLeft(width: 40, height: 20)))
        #expect(bitmap.width == 40 && bitmap.height == 20)
        #expect(bitmap.pixel(x: 1, y: 1).r < 50, "ink stays top left")
        #expect(bitmap.pixel(x: 38, y: 18).r > 200)
    }

    @Test func rotatingCounterClockwiseMovesTheTopLeftToTheBottomLeft() throws {
        let turned = inkTopLeft(width: 40, height: 20).rotatedCounterClockwise(degrees: 90)
        #expect(abs(turned.size.width - 20) < 0.001 && abs(turned.size.height - 40) < 0.001)
        let bitmap = try #require(SignatureImage.bitmap(from: turned))
        #expect(bitmap.pixel(x: 1, y: 38).r < 50, "ink now bottom left")
        #expect(bitmap.pixel(x: 1, y: 1).r > 200)
    }

    @Test func imageDataKeepsItsScale() throws {
        let png = try #require(inkTopLeft(width: 30, height: 12).pngBytes)
        let image = try #require(PlatformImage(data: png, scale: 3))
        #expect(abs(image.size.width - 10) < 0.001 && abs(image.size.height - 4) < 0.001)
        #expect(image.scale == 3)
        #expect(image.cgImageValue?.width == 30)
    }

    @Test func checkMarkIsDrawnInInk() throws {
        let image = Mark.check.image(side: 64)
        let cgImage = try #require(image.cgImageValue)
        #expect(max(cgImage.width, cgImage.height) == 64)
        var dark = 0
        let pixels = MarkupFixture.rgba(cgImage)
        for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index] < 90 && pixels[index + 3] > 200 { dark += 1 }
        #expect(dark > 50)
    }
}
