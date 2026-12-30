import Foundation
import PDFKit
import Testing
import UIKit
@testable import PDFoundry

/// What a redaction must not leave behind next to the blacked-out words: what the crop hides, and the titles of contents
/// entries that lead to the page.
@MainActor
struct RedactionTraceTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("RedactionTraceTests")
    }

    // MARK: Outside the crop box

    private static let media = CGRect(x: 0, y: 0, width: 612, height: 792)
    /// Its origin is not 0,0, and all four margins differ.
    private static let crop = CGRect(x: 100, y: 150, width: 400, height: 500)
    /// Blue, inside the crop box, off its centre.
    private static let inside = CGRect(x: 130, y: 560, width: 80, height: 50)

    /// A page with a red band along each edge, outside the crop box, and a blue block inside it.
    private static func bordered(rotation: Int) -> Data {
        let content = """
        1 0 0 rg 0 0 612 100 re f 0 692 612 100 re f 0 0 60 792 re f 552 0 60 792 re f
        0 0 1 rg \(inside.minX) \(inside.minY) \(inside.width) \(inside.height) re f
        """
        return RawPDF.build([
            1: RawPDF.object("<< /Type /Catalog /Pages 2 0 R >>"),
            2: RawPDF.object("<< /Type /Pages /Kids [3 0 R] /Count 1 >>"),
            3: RawPDF.object("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /CropBox [\(crop.minX) \(crop.minY) \(crop.maxX) \(crop.maxY)] /Rotate \(rotation) /Contents 4 0 R /Resources << >> >>"),
            4: RawPDF.stream("", Data(content.utf8)),
        ])
    }

    private func count(_ image: CGImage, where matches: (UInt8, UInt8, UInt8) -> Bool) -> Int {
        let pixels = MarkupFixture.rgba(image)
        return stride(from: 0, to: pixels.count, by: 4).reduce(0) { $0 + (matches(pixels[$1], pixels[$1 + 1], pixels[$1 + 2]) ? 1 : 0) }
    }

    @Test(arguments: [0, 90, 180, 270])
    func whatTheCropHidesIsNotInTheRedactedPage(rotation: Int) async throws {
        let url = try MarkupFixture.write(Self.bordered(rotation: rotation), named: "Cropped \(rotation).pdf", in: folder)
        // The view has to last: PDFKit lays it out a moment after a page was turned, and on a real iPhone it crashed when the
        // view was already gone.
        let (model, view) = await MarkupFixture.open(url)
        let page = try #require(model.document?.page(at: 0))
        let shownBefore = try #require(PageImage.image(of: page, dpi: 72))
        let isRed: (UInt8, UInt8, UInt8) -> Bool = { $0 > 150 && $1 < 100 && $2 < 100 }
        let isBlue: (UInt8, UInt8, UInt8) -> Bool = { $2 > 150 && $0 < 100 && $1 < 100 }
        #expect(count(try #require(PageImage.image(of: page, dpi: 72, box: .mediaBox)), where: isRed) > 10_000, "the fixture has it")

        let box = CGRect(x: 300, y: 200, width: 100, height: 40)
        model.addRedaction(box, page: 0)
        await model.applyRedactions()

        let saved = try #require(PDFDocument(url: url)?.page(at: 0))
        #expect(saved.rotation == rotation)
        #expect(saved.bounds(for: .mediaBox) == Self.media)
        #expect(saved.bounds(for: .cropBox) == Self.crop)
        // As shown, only the black box is new.
        let shown = try #require(PageImage.image(of: saved, dpi: 72))
        #expect(shown.width == shownBefore.width && shown.height == shownBefore.height)
        let boxShare = Double(box.width * box.height / (Self.crop.width * Self.crop.height))
        #expect(MarkupFixture.difference(shownBefore, shown) < boxShare + 0.01)
        #expect(count(shown, where: isBlue) > 3500, "what is inside stays")
        let black = try #require(MarkupFixture.darkCentre(shown, threshold: 20))
        let expected = MarkupFixture.displayedFraction(of: CGPoint(x: box.midX, y: box.midY), on: saved)
        #expect(abs(black.x - expected.x) < 0.01 && abs(black.y - expected.y) < 0.01)

        // After Reset Crop the area outside is blank.
        model.resetCrop(pages: [0])
        let whole = try #require(PDFDocument(url: url)?.page(at: 0))
        #expect(whole.bounds(for: .cropBox) == Self.media)
        let all = try #require(PageImage.image(of: whole, dpi: 72))
        #expect(count(all, where: isRed) == 0, "nothing from outside the crop")
        #expect(count(all, where: isBlue) > 3500, "the inside is still in its place")
        #expect(view.document != nil)
    }

    // MARK: Contents

    /// Three pages. The contents lead to page 2 directly, by name, by a named action and by a direct action, one of
    /// them below an entry for page 1; the last entry leads to page 3.
    private static func contentsPDF() -> Data {
        let o = RawPDF.object
        let page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >>"
        return RawPDF.build([
            1: o("<< /Type /Catalog /Pages 2 0 R /Outlines 10 0 R /Names << /Dests << /Names [(two) [4 0 R /XYZ 0 700 0]] >> >> >>"),
            2: o("<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>"), 3: o(page), 4: o(page), 5: o(page),
            10: o("<< /Type /Outlines /First 11 0 R /Last 15 0 R /Count 5 >>"),
            11: o("<< /Title (First) /Parent 10 0 R /Next 12 0 R /Dest [3 0 R /Fit] /First 16 0 R /Last 16 0 R /Count 1 >>"),
            12: o("<< /Title (HINT direct) /Parent 10 0 R /Prev 11 0 R /Next 13 0 R /Dest [4 0 R /XYZ 0 700 0] >>"),
            13: o("<< /Title (HINT named) /Parent 10 0 R /Prev 12 0 R /Next 14 0 R /Dest (two) >>"),
            14: o("<< /Title (HINT action) /Parent 10 0 R /Prev 13 0 R /Next 15 0 R /A << /S /GoTo /D (two) >> >>"),
            15: o("<< /Title (Last) /Parent 10 0 R /Prev 14 0 R /Dest [5 0 R /Fit] >>"),
            16: o("<< /Title (HINT below) /Parent 11 0 R /A << /S /GoTo /D [4 0 R /XYZ 0 700 0] >> >>"),
        ])
    }

    /// Every entry as "depth title > page".
    private func contents(_ document: PDFDocument?) -> [String] {
        guard let document, let root = document.outlineRoot else { return [] }
        func list(_ item: PDFOutline, _ depth: Int) -> [String] {
            (0..<item.numberOfChildren).compactMap { item.child(at: $0) }.flatMap { child in
                let page = (child.destination ?? (child.action as? PDFActionGoTo)?.destination)?.page.map { document.index(for: $0) + 1 }
                return ["\(depth) \(child.label ?? "") > \(page.map(String.init) ?? "nowhere")"] + list(child, depth + 1)
            }
        }
        return list(root, 0)
    }

    private static let before = ["0 First > 1", "1 HINT below > 2", "0 HINT direct > 2", "0 HINT named > 2", "0 HINT action > 2", "0 Last > 3"]
    private static let after = ["0 First > 1", "1 Page 2 > 2", "0 Page 2 > 2", "0 Page 2 > 2", "0 Page 2 > 2", "0 Last > 3"]

    @Test func contentsEntriesOfARedactedPageLoseTheirTitles() async throws {
        let url = try MarkupFixture.write(Self.contentsPDF(), named: "Contents.pdf", in: folder)
        let (model, _) = await MarkupFixture.open(url)
        #expect(contents(model.document) == Self.before)
        model.addRedaction(CGRect(x: 100, y: 100, width: 200, height: 40), page: 1)
        await model.applyRedactions()

        #expect(contents(model.document) == Self.after)
        #expect(contents(PDFDocument(url: url)) == Self.after)
        #expect(model.outline.map(\.label) == ["First", "Page 2", "Page 2", "Page 2", "Last"], "the Contents list says the same")
        for title in ["HINT direct", "HINT named", "HINT action", "HINT below"] {
            #expect(!RedactionTests.contains(title, inFile: try Data(contentsOf: url)), "\(title) is gone from the file")
        }

        model.undo()
        #expect(contents(model.document) == Self.before)
        #expect(contents(PDFDocument(url: url)) == Self.before)
        model.redo()
        #expect(contents(PDFDocument(url: url)) == Self.after)
        #expect(model.revertToOriginal())
        #expect(contents(model.document) == Self.before)
        #expect(contents(PDFDocument(url: url)) == Self.before)
    }

    @Test func makeSearchableKeepsTheTitles() async throws {
        let url = try MarkupFixture.write(Self.contentsPDF(), named: "Kept.pdf", in: folder)
        let (model, _) = await MarkupFixture.open(url)
        let old = try #require(model.document?.page(at: 1)), new = try #require(old.copy() as? PDFPage)
        model.replacePages([ReaderModel.PageSwap(old: old, new: new)])
        #expect(contents(PDFDocument(url: url)) == Self.before)
    }
}
