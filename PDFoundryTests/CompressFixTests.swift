import PDFKit
import Testing
import UIKit
@testable import PDFoundry

/// Compress never changes how a picture looks beyond JPEG loss: images it can't re-encode exactly are left alone.
@MainActor
struct CompressFixTests {
    private let side = 500

    private func render(_ data: Data) throws -> CGImage {
        let page = try #require(PDFDocument(data: data)?.page(at: 0))
        return try #require(PageImage.image(of: page, dpi: 36))
    }

    /// The result, if any, looks like the source.
    private func expectSameLook(_ source: Data, _ result: Data?) throws {
        guard let result else { return }
        // JPEG changes single pixels of noise a lot; on average the picture must stay the same.
        let a = MarkupFixture.rgba(try render(source)), b = MarkupFixture.rgba(try render(result))
        #expect(a.count == b.count)
        let total = zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        let mean = Double(total) / Double(max(a.count, 1))
        #expect(mean < 12, "the picture looks different (mean difference \(mean))")
    }

    private func rgbImage(length: String? = nil, extra: String = "") -> Data {
        let pixels = RawPDF.flate(RawPDF.noise(width: side, height: side, components: 3))
        return RawPDF.stream("/Type /XObject /Subtype /Image /Width \(side) /Height \(side) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode \(extra)",
                             pixels, length: length)
    }

    @Test func plainRGBImageIsCompressed() throws {
        let source = RawPDF.imagePage(rgbImage())
        let result = try Compress.compress(source, password: nil, level: .smaller, name: "x")
        #expect(result != nil)
        try expectSameLook(source, result)
    }

    @Test func indirectLengthIsReadWhole() throws {
        let pixels = RawPDF.flate(RawPDF.noise(width: side, height: side, components: 3))
        let image = RawPDF.stream("/Type /XObject /Subtype /Image /Width \(side) /Height \(side) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode",
                                  pixels, length: "12 0 R")
        let source = RawPDF.imagePage(image, extra: [12: RawPDF.object("\(pixels.count)")])
        let found = ImageObjects.find(in: source)
        #expect(found.first?.stream.count == pixels.count, "the whole stream, not \(found.first?.stream.count ?? -1) bytes")
        let result = try Compress.compress(source, password: nil, level: .smaller, name: "x")
        #expect(result != nil)
        try expectSameLook(source, result)
    }

    @Test func indexedImageIsLeftAlone() throws {
        let palette = "<FF0000 00FF00 0000FF FFFF00>"
        let pixels = RawPDF.noise(width: side, height: side, components: 1).map { $0 % 4 }
        let image = RawPDF.stream("/Type /XObject /Subtype /Image /Width \(side) /Height \(side) /ColorSpace [/Indexed /DeviceRGB 3 \(palette)] /BitsPerComponent 8 /Filter /FlateDecode",
                                  RawPDF.flate(Data(pixels)))
        let source = RawPDF.imagePage(image)
        #expect(ImageObjects.find(in: source).isEmpty)
        #expect(try Compress.compress(source, password: nil, level: .smallest, name: "x") == nil)
    }

    @Test func separationImageIsLeftAlone() throws {
        let image = RawPDF.stream("/Type /XObject /Subtype /Image /Width \(side) /Height \(side) /ColorSpace [/Separation /Spot /DeviceCMYK << /FunctionType 2 /Domain [0 1] /C0 [0 0 0 0] /C1 [0 0 0 1] /N 1 >>] /BitsPerComponent 8 /Filter /FlateDecode",
                                  RawPDF.flate(RawPDF.noise(width: side, height: side, components: 1)))
        let source = RawPDF.imagePage(image)
        #expect(ImageObjects.find(in: source).isEmpty)
        #expect(try Compress.compress(source, password: nil, level: .smallest, name: "x") == nil)
    }

    @Test func iccBasedRGBIsCompressedButLabIsNot() throws {
        let icc = RawPDF.stream("/N 3 /Alternate /DeviceRGB", Data(repeating: 0, count: 16))
        let rgb = RawPDF.stream("/Type /XObject /Subtype /Image /Width \(side) /Height \(side) /ColorSpace [/ICCBased 9 0 R] /BitsPerComponent 8 /Filter /FlateDecode",
                                RawPDF.flate(RawPDF.noise(width: side, height: side, components: 3)))
        #expect(ImageObjects.find(in: RawPDF.imagePage(rgb, extra: [9: icc])).count == 1)
        let lab = RawPDF.stream("/Type /XObject /Subtype /Image /Width \(side) /Height \(side) /ColorSpace [/Lab << /WhitePoint [0.95 1 1.09] >>] /BitsPerComponent 8 /Filter /FlateDecode",
                                RawPDF.flate(RawPDF.noise(width: side, height: side, components: 3)))
        #expect(ImageObjects.find(in: RawPDF.imagePage(lab)).isEmpty)
        let decode = rgbImage(extra: "/Decode [1 0 1 0 1 0]")
        #expect(ImageObjects.find(in: RawPDF.imagePage(decode)).isEmpty)
    }

    @Test func aStreamThatDoesNotDecodeToItsSizeIsSkipped() throws {
        // Says 500 x 500 but holds pixels for 400 x 400.
        let short = RawPDF.stream("/Type /XObject /Subtype /Image /Width \(side) /Height \(side) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode",
                                  RawPDF.flate(RawPDF.noise(width: 400, height: 400, components: 3)))
        let found = ImageObjects.find(in: RawPDF.imagePage(short))
        #expect(found.allSatisfy { $0.recompressed(maximumSide: 2000, quality: 0.6) == nil })
    }

    @Test func onlyTheLatestVersionOfAnObjectIsUsed() throws {
        // The first version of object 5 is a large noisy picture; an update replaces it with a small grey one.
        let original = RawPDF.imagePage(rgbImage())
        let grey = RawPDF.stream("/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8",
                                 Data([128, 128, 128, 128]))
        let updated = RawPDF.update(original, with: [5: grey])
        let found = ImageObjects.find(in: updated)
        #expect(found.allSatisfy { $0.width == 2 }, "the old version is not looked at")
        let result = try Compress.compress(updated, password: nil, level: .smaller, name: "x")
        try expectSameLook(updated, result)
    }

    // MARK: /DecodeParms by reference

    /// `noise` with TIFF predictor 2: each sample is stored as the difference to the one beside it.
    private func differenced() -> Data {
        var bytes = [UInt8](RawPDF.noise(width: side, height: side, components: 3))
        for row in 0..<side {
            for column in stride(from: side * 3 - 1, through: 3, by: -1) {
                bytes[row * side * 3 + column] = bytes[row * side * 3 + column] &- bytes[row * side * 3 + column - 3]
            }
        }
        return Data(bytes)
    }

    private func parmsImage(_ entry: String, _ bytes: Data) -> Data {
        RawPDF.stream("/Type /XObject /Subtype /Image /Width \(side) /Height \(side) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode \(entry)",
                      RawPDF.flate(bytes))
    }

    @Test(arguments: ["/DecodeParms 9 0 R", "/DecodeParms [9 0 R]", "/DP 9 0 R", "/DecodeParms 10 0 R",
                      "/DecodeParms << /Predictor 11 0 R /Colors 3 /Columns 500 >>", "/DecodeParms 77 0 R"])
    func aPredictorBehindAReferenceNeverRuinsThePicture(entry: String) throws {
        let source = RawPDF.imagePage(parmsImage(entry, differenced()), extra: [
            9: RawPDF.object("<< /Predictor 2 /Colors 3 /Columns \(side) >>"), 10: RawPDF.object("9 0 R"), 11: RawPDF.object("2"),
        ])
        #expect(ImageObjects.find(in: source).allSatisfy { $0.recompressed(maximumSide: 300, quality: 0.4) == nil }, "left as it is")
    }

    @Test(arguments: ["/DecodeParms 9 0 R", "/DecodeParms [9 0 R]", "/DecodeParms null", "/DecodeParms [null]"])
    func harmlessParametersBehindAReferenceStillCompress(entry: String) throws {
        let source = RawPDF.imagePage(parmsImage(entry, RawPDF.noise(width: side, height: side, components: 3)),
                                      extra: [9: RawPDF.object("<< /Predictor 1 >>")])
        let result = try Compress.compress(source, password: nil, level: .smaller, name: "x")
        #expect(result != nil)
        try expectSameLook(source, result)
    }

    /// A PNG predictor behind a reference is undone like one in the picture's own dictionary.
    @Test func aPNGPredictorBehindAReferenceIsUndone() throws {
        let row = side * 3
        let pixels = [UInt8](RawPDF.noise(width: side, height: side, components: 3))
        var filtered: [UInt8] = []
        for index in 0..<side {
            filtered.append(1)
            for column in 0..<row { filtered.append(pixels[index * row + column] &- (column >= 3 ? pixels[index * row + column - 3] : 0)) }
        }
        let source = RawPDF.imagePage(parmsImage("/DecodeParms 9 0 R", Data(filtered)),
                                      extra: [9: RawPDF.object("<< /Predictor 15 /Colors 3 /Columns \(side) >>")])
        let result = try Compress.compress(source, password: nil, level: .smaller, name: "x")
        #expect(result != nil)
        try expectSameLook(source, result)
    }

    // MARK: Layers, colour profiles and objects inside streams

    @Test func aPictureOnALayerIsLeftAlone() {
        #expect(ImageObjects.find(in: RawPDF.imagePage(rgbImage(extra: "/OC 9 0 R"), extra: [9: RawPDF.object("<< /Type /OCG /Name (Layer) >>")])).isEmpty)
    }

    private func colored(_ space: String, components: Int = 3) -> Data {
        RawPDF.stream("/Type /XObject /Subtype /Image /Width \(side) /Height \(side) /ColorSpace \(space) /BitsPerComponent 8 /Filter /FlateDecode",
                      RawPDF.flate(RawPDF.noise(width: side, height: side, components: components)))
    }

    /// What the new version of the first picture in `source` says before its bytes, and the picture itself.
    private func rewritten(_ source: Data, maximumSide: CGFloat = 200) throws -> (dictionary: String, image: CGImage) {
        let body = try #require(ImageObjects.find(in: source).first?.recompressed(maximumSide: maximumSide, quality: 0.6)).body
        let start = try #require(body.range(of: Data("stream\n".utf8)))
        let jpeg = try #require(UIImage(data: body[start.upperBound...])?.cgImage)
        return (String(decoding: body[..<start.lowerBound], as: UTF8.self), jpeg)
    }

    @Test(arguments: [("[/ICCBased 9 0 R]", 3), ("[ /ICCBased 9 0 R ]", 3), ("10 0 R", 3), ("[/ICCBased 11 0 R]", 1), ("/DeviceRGB", 3), ("/DeviceGray", 1)])
    func theColourSpaceStaysAsItWas(space: String, components: Int) throws {
        let source = RawPDF.imagePage(colored(space, components: components), extra: [
            9: RawPDF.stream("/N 3 /Alternate /DeviceRGB", Data(repeating: 0, count: 16)), 10: RawPDF.object("[/ICCBased 9 0 R]"),
            11: RawPDF.stream("/N 1", Data(repeating: 0, count: 16)),
        ])
        let new = try rewritten(source)
        #expect(new.dictionary.contains("/ColorSpace \(space) /BitsPerComponent"), "\(new.dictionary)")
        #expect(new.image.colorSpace?.numberOfComponents == components)
    }

    @Test func aProfileWithAnotherNumberOfColoursIsLeftAlone() {
        let source = RawPDF.imagePage(colored("[/ICCBased 9 0 R]"), extra: [9: RawPDF.stream("/N 4", Data(repeating: 0, count: 16))])
        #expect(ImageObjects.find(in: source).isEmpty)
    }

    /// A JPEG that carries a profile of its own: the PDF's colour space counts, so its numbers must not be converted.
    @Test(arguments: [200.0, 2000.0])
    func theNumbersOfAJPEGWithAProfileStay(maximumSide: Double) throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.adobeRGB1998))
        let context = try #require(CGContext(data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let green = try #require(CGColor(colorSpace: space, components: [0.2, 0.8, 0.2, 1]))
        context.setFillColor(green)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
        let jpeg = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil))
        let picture = try #require(context.makeImage())
        CGImageDestinationAddImage(destination, picture, [kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        // Unused bytes after the picture, so that the new one is smaller.
        jpeg.append(Data(repeating: 0, count: 60_000))
        let icc = try #require(space.copyICCData() as Data?)
        let source = RawPDF.imagePage(RawPDF.stream("/Type /XObject /Subtype /Image /Width 400 /Height 400 /ColorSpace [/ICCBased 9 0 R] /BitsPerComponent 8 /Filter /DCTDecode", jpeg as Data),
                                      extra: [9: RawPDF.stream("/N 3", icc)])
        let new = try rewritten(source, maximumSide: maximumSide).image
        let data = try #require(new.dataProvider?.data as Data?)
        let offset = new.bytesPerRow * (new.height / 2) + new.bitsPerPixel / 8 * (new.width / 2)
        let pixel = (0..<3).map { Int(data[offset + $0]) }
        #expect(abs(pixel[0] - 51) <= 4 && abs(pixel[1] - 204) <= 4 && abs(pixel[2] - 51) <= 4, "\(pixel)")
    }

    /// An attached PDF, stored as it is, has objects of its own. They are not this file's.
    @Test(arguments: ["direct", "later", "earlier", "missing"])
    func objectsInsideAStreamAreNotTheFiles(length: String) throws {
        let grey = RawPDF.stream("/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode", RawPDF.flate(Data([1, 2, 3, 4])))
        let attached = length == "missing"
            ? Data("\n5 0 obj\n<< /Fake true >>\nendobj\n77 0 obj\n<< >>\nendobj\n".utf8)
            : RawPDF.build([5: grey, 77: RawPDF.object("<< >>")])
        let says = ["direct": nil, "later": "12 0 R", "earlier": "4 0 R", "missing": "99 0 R"][length] ?? nil
        var objects: [Int: Data] = [
            1: RawPDF.object("<< /Type /Catalog /Pages 2 0 R >>"), 2: RawPDF.object("<< /Type /Pages /Kids [3 0 R] /Count 1 >>"),
            3: RawPDF.object("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >>"), 4: RawPDF.object("\(attached.count)"),
            5: rgbImage(), 9: RawPDF.stream("/Type /EmbeddedFile", attached, length: says), 12: RawPDF.object("\(attached.count)"),
        ]
        objects[13] = RawPDF.object("<< /After true >>")
        let source = RawPDF.build(objects)
        #expect(ImageObjects.latestObjects(in: source).keys.sorted() == [1, 2, 3, 4, 5, 9, 12, 13])
        #expect(ImageObjects.find(in: source).map(\.width) == [side])
    }
}
