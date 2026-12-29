import PencilKit
import Testing
import UIKit
@testable import PDFoundry

/// Signature from an image: background removal, trimming, decoding and saving (spec 2026-12-16).
@MainActor
struct SignatureImageTests {
    typealias Bitmap = SignatureImage.Bitmap

    /// A `width` x `height` bitmap filled with `fill`, with `ink` painted over `inkRect`.
    private func bitmap(_ width: Int, _ height: Int, fill: [UInt8],
                        ink: [UInt8] = [], inkRect: (x: Range<Int>, y: Range<Int>)? = nil) -> Bitmap {
        var pixels = [UInt8]()
        pixels.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                if let inkRect, inkRect.x.contains(x), inkRect.y.contains(y) {
                    pixels += ink
                } else {
                    pixels += fill
                }
            }
        }
        return Bitmap(width: width, height: height, pixels: pixels)
    }

    /// Black or Blue applies to the whole signature, also to what was drawn before the colour was chosen.
    @Test func anotherInkColourChangesEveryStrokeAlreadyDrawn() {
        let drawing = PKDrawing(strokes: [
            MarkupFixture.stroke(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 80, y: 40)),
            MarkupFixture.stroke(from: CGPoint(x: 90, y: 40), to: CGPoint(x: 160, y: 10)),
        ])
        let blue = drawing.recolored(UIColor(red: 0.05, green: 0.2, blue: 0.62, alpha: 1))
        #expect(blue.strokes.count == 2)
        #expect(blue.bounds == drawing.bounds, "only the colour changes")
        for stroke in blue.strokes {
            var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
            stroke.ink.color.getRed(&r, green: &g, blue: &b, alpha: &a)
            #expect(abs(r - 0.05) < 0.02 && abs(g - 0.2) < 0.02 && abs(b - 0.62) < 0.02 && a == 1)
        }
    }

    @Test func whitePaperBecomesTransparentAndBlackInkStaysOpaque() {
        let source = bitmap(100, 50, fill: [255, 255, 255, 255], ink: [0, 0, 0, 255], inkRect: (20..<30, 10..<15))
        let cleaned = SignatureImage.removeBackground(source)
        #expect(cleaned.alpha(x: 0, y: 0) == 0)
        #expect(cleaned.alpha(x: 99, y: 49) == 0)
        let ink = cleaned.pixel(x: 25, y: 12)
        #expect(ink.a == 255)
        #expect(ink.r == 0 && ink.g == 0 && ink.b == 0)
    }

    @Test func greyPaperIsRemovedAndBlueInkStaysBlue() {
        // Grey paper (luminance 200), as in a dim photo of white paper.
        let source = bitmap(80, 40, fill: [200, 200, 200, 255], ink: [30, 40, 140, 255], inkRect: (10..<40, 10..<20))
        let cleaned = SignatureImage.removeBackground(source)
        #expect(cleaned.alpha(x: 2, y: 2) == 0)
        let ink = cleaned.pixel(x: 20, y: 15)
        #expect(ink.a == 255)
        #expect(ink.b > ink.r)
        // The paper tint is undone: 140 * 255 / 200 = 178.5, rounded.
        #expect(ink.b == 179)
    }

    @Test func edgesFadeSoftlyBetweenTheThresholds() {
        // Paper 240; a pixel 39 darker is halfway up the 18...60 ramp.
        let source = bitmap(20, 20, fill: [240, 240, 240, 255], ink: [201, 201, 201, 255], inkRect: (0..<1, 0..<1))
        let alpha = SignatureImage.removeBackground(source).alpha(x: 0, y: 0)
        #expect(alpha > 120 && alpha < 135)
    }

    @Test func faintShadingIsDropped() {
        // Paper 240; a pixel 22 darker has a ramp alpha of about 24, below 32, so it goes.
        let source = bitmap(20, 20, fill: [240, 240, 240, 255], ink: [218, 218, 218, 255], inkRect: (0..<1, 0..<1))
        #expect(SignatureImage.removeBackground(source).alpha(x: 0, y: 0) == 0)
        #expect(SignatureImage.process(source, removeBackground: true) == nil)
    }

    @Test func softEdgesAtOrAboveTheCutoffAreKept() {
        // Paper 240; a pixel 24 darker has a ramp alpha of about 36, kept as it is.
        let source = bitmap(20, 20, fill: [240, 240, 240, 255], ink: [216, 216, 216, 255], inkRect: (0..<1, 0..<1))
        let alpha = SignatureImage.removeBackground(source).alpha(x: 0, y: 0)
        #expect(alpha >= 32 && alpha < 40)
    }

    @Test func pixelsTransparentInTheSourceStayTransparent() {
        let source = bitmap(30, 30, fill: [255, 255, 255, 255], ink: [0, 0, 0, 0], inkRect: (5..<10, 5..<10))
        #expect(SignatureImage.removeBackground(source).alpha(x: 7, y: 7) == 0)
    }

    /// See-through pixels are white paper, whatever colour is stored in them: the paper level is measured on what is seen.
    @Test func aSeeThroughPictureCountsAsWhitePaper() {
        // Ink of luminance 200 on nothing. On white paper it is 55 darker: a ramp of (55 - 18) / 42, alpha 225.
        let source = bitmap(100, 50, fill: [0, 0, 0, 0], ink: [200, 200, 200, 255], inkRect: (20..<30, 10..<15))
        let onWhite = bitmap(100, 50, fill: [255, 255, 255, 255], ink: [200, 200, 200, 255], inkRect: (20..<30, 10..<15))
        let cleaned = SignatureImage.removeBackground(source)
        #expect(cleaned == SignatureImage.removeBackground(onWhite))
        #expect(cleaned.pixel(x: 25, y: 12) == (200, 200, 200, 225))
        #expect(cleaned.alpha(x: 0, y: 0) == 0)
    }

    /// Half see-through black is grey 127 on paper: far darker than the paper, so it is ink, and opaque.
    @Test func softEdgesAreLaidOnWhite() {
        let source = bitmap(40, 40, fill: [0, 0, 0, 0], ink: [0, 0, 0, 128], inkRect: (5..<10, 5..<10))
        #expect(SignatureImage.removeBackground(source).pixel(x: 7, y: 7) == (127, 127, 127, 255))
        // Nearly invisible ink is paper.
        let faint = bitmap(40, 40, fill: [0, 0, 0, 0], ink: [0, 0, 0, 10], inkRect: (5..<10, 5..<10))
        #expect(SignatureImage.process(faint, removeBackground: true) == nil)
    }

    /// The same from a picture file: decoding keeps colours apart from how see-through they are.
    @Test func aSeeThroughFileIsCleanedLikeOneOnWhite() throws {
        func file(_ paper: UIColor?) throws -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            return UIGraphicsImageRenderer(size: CGSize(width: 120, height: 60), format: format).pngData { context in
                if let paper {
                    paper.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 120, height: 60))
                }
                UIColor(red: 0.1, green: 0.2, blue: 0.8, alpha: 0.5).setFill()
                context.fill(CGRect(x: 30, y: 20, width: 50, height: 10))
            }
        }
        let clearFile = try #require(SignatureImage.decode(try file(nil))), whiteFile = try #require(SignatureImage.decode(try file(.white)))
        let clear = try #require(SignatureImage.process(clearFile, removeBackground: true))
        let white = try #require(SignatureImage.process(whiteFile, removeBackground: true))
        #expect(clear.width == white.width && clear.height == white.height && clear.width == 62)
        #expect(zip(clear.pixels, white.pixels).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
    }

    @Test func anAllWhiteImageLeavesNothing() {
        let source = bitmap(64, 64, fill: [255, 255, 255, 255])
        #expect(SignatureImage.process(source, removeBackground: true) == nil)
    }

    @Test func trimKeepsTheInkPlusASixPixelMargin() throws {
        let source = bitmap(100, 50, fill: [255, 255, 255, 255], ink: [0, 0, 0, 255], inkRect: (20..<30, 10..<15))
        let result = try #require(SignatureImage.process(source, removeBackground: true))
        #expect(result.width == 10 + 12)
        #expect(result.height == 5 + 12)
        #expect(result.alpha(x: 6, y: 6) == 255)
        #expect(result.alpha(x: 5, y: 6) == 0)
        #expect(result.alpha(x: 0, y: 0) == 0)
    }

    @Test func trimMarginStaysInsideTheImage() throws {
        let source = bitmap(40, 30, fill: [255, 255, 255, 255], ink: [0, 0, 0, 255], inkRect: (0..<5, 27..<30))
        let result = try #require(SignatureImage.process(source, removeBackground: true))
        #expect(result.width == 5 + 6)
        #expect(result.height == 3 + 6)
        #expect(result.alpha(x: 0, y: result.height - 1) == 255)
    }

    @Test func aTransparentPNGPassesThroughUnchangedWhenOff() throws {
        // Ink to the edges with soft (half transparent) pixels: nothing to trim, nothing changed.
        var source = bitmap(12, 8, fill: [10, 20, 200, 255])
        source.pixels[3] = 128
        source.pixels[(8 * 12 - 1) * 4 + 3] = 1
        #expect(SignatureImage.process(source, removeBackground: false) == source)
    }

    @Test func offTrimsOnlyFullyTransparentBorders() throws {
        let source = bitmap(50, 40, fill: [0, 0, 0, 0], ink: [10, 20, 200, 3], inkRect: (10..<20, 5..<9))
        let result = try #require(SignatureImage.process(source, removeBackground: false))
        #expect(result.width == 10 && result.height == 4)
        #expect(result.pixel(x: 0, y: 0) == (10, 20, 200, 3))
    }

    @Test func aFullyTransparentImageLeavesNothingWhenOff() {
        #expect(SignatureImage.process(bitmap(10, 10, fill: [0, 0, 0, 0]), removeBackground: false) == nil)
    }

    // MARK: Decoding

    private func uiImage(width: Int, height: Int, orientation: UIImage.Orientation = .up) -> UIImage {
        UIImage(cgImage: inkTopLeft(width: width, height: height).cgImage!, scale: 1, orientation: orientation)
    }

    /// White, with black ink in the top left quarter.
    private func inkTopLeft(width: Int, height: Int) -> PlatformImage {
        let format = TestImageRendererFormat()
        format.scale = 1
        return TestImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            PlatformColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            PlatformColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width / 4, height: height / 4))
        }
    }

    @Test func largeImagesAreScaledDownToSixteenHundredPixels() throws {
        let result = try #require(SignatureImage.bitmap(from: uiImage(width: 3200, height: 1000)))
        #expect(result.width == 1600 && result.height == 500)
    }

    @Test func smallImagesAreNeverEnlarged() throws {
        let result = try #require(SignatureImage.bitmap(from: uiImage(width: 300, height: 120)))
        #expect(result.width == 300 && result.height == 120)
    }

    @Test func orientationIsApplied() throws {
        // Stored 40 x 20 with the ink top left, shown rotated a quarter turn clockwise: upright it is 20 x 40,
        // with the ink in the top right corner.
        let result = try #require(SignatureImage.bitmap(from: uiImage(width: 40, height: 20, orientation: .right)))
        #expect(result.width == 20 && result.height == 40)
        #expect(result.pixel(x: 18, y: 1).r < 50)
        #expect(result.pixel(x: 1, y: 1).r > 200)
    }

    @Test func decodedPNGDataIsDownscaledAndUnreadableDataIsRefused() throws {
        let data = try #require(uiImage(width: 2000, height: 800).pngBytes)
        let result = try #require(SignatureImage.decode(data))
        #expect(result.width == 1600 && result.height == 640)
        #expect(SignatureImage.decode(Data("not an image".utf8)) == nil)
    }

    // MARK: Store

    @Test func aProcessedImageIsSavedAndListedLikeADrawnOne() throws {
        let root = try MarkupFixture.folder("SignatureImageTests")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = bitmap(300, 120, fill: [230, 230, 225, 255], ink: [20, 30, 120, 255], inkRect: (40..<260, 50..<70))
        let cleaned = try #require(SignatureImage.process(source, removeBackground: true))
        let image = try #require(SignatureImage.image(from: cleaned))
        #expect(image.scale == 3)

        let store = SignatureStore(kind: .signature, root: root)
        store.add(image)
        #expect(store.signatures.count == 1)
        let saved = try #require(store.signatures.first?.image.cgImageValue)
        #expect(saved.width == cleaned.width && saved.height == cleaned.height)
        #expect(SignatureStore(kind: .signature, root: root).signatures.count == 1)
    }
}
