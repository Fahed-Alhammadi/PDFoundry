import PDFKit
import Testing
import UIKit
@testable import PDFoundry

/// Page changes are ordinary Undo steps saved as they are made, and a file never carries anything of pages that
/// aren't in it.
@MainActor
struct PageChangeTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("PageChangeTests")
    }

    /// Four pages. Page 1 has everything that can lead to another page: links (direct, by action, by name), a mark
    /// whose /P is another page, a reply to another page's note, and a field whose parent holds fields of page 2.
    /// Page 3 links to page 1. The words of page N are PAGE<N>WORD; everything that belongs to page 2 says SECRET.
    static func tangled() -> Data {
        func page(_ number: Int, annots: String = "", extra: String = "") -> Data {
            RawPDF.object("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents \(number + 1) 0 R /Resources << /Font << /F1 9 0 R >> >> /Annots [\(annots)] \(extra) >>")
        }
        func text(_ words: String) -> Data { RawPDF.stream("", Data("BT /F1 24 Tf 90 600 Td (\(words)) Tj ET".utf8)) }
        let link = "/Type /Annot /Subtype /Link /Border [0 0 0]"
        return RawPDF.build([
            1: RawPDF.object("""
            << /Type /Catalog /Pages 2 0 R /Outlines 40 0 R /StructTreeRoot 50 0 R /MarkInfo << /Marked true >>
            /Names << /Dests << /Names [(named) [5 0 R /Fit]] >> >> /AcroForm << /Fields [30 0 R] /DA (/F1 12 Tf 0 g) /DR << /Font << /F1 9 0 R >> >> >> >>
            """),
            2: RawPDF.object("<< /Type /Pages /Kids [3 0 R 5 0 R 7 0 R 10 0 R] /Count 4 >>"),
            3: page(3, annots: "20 0 R 21 0 R 22 0 R 23 0 R 24 0 R 25 0 R 31 0 R", extra: "/StructParents 0"),
            4: text("PAGE1WORD"),
            5: page(5, annots: "26 0 R 32 0 R", extra: "/StructParents 1"),
            6: text("PAGE2WORD SECRET"),
            7: page(7, annots: "27 0 R"),
            8: text("PAGE3WORD"),
            9: RawPDF.object("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"),
            10: page(10),
            11: text("PAGE4WORD"),
            20: RawPDF.object("<< \(link) /Rect [80 500 200 520] /Dest [5 0 R /Fit] >>"),
            21: RawPDF.object("<< \(link) /Rect [80 470 200 490] /A << /S /GoTo /D [5 0 R /XYZ 0 700 0] >> >>"),
            22: RawPDF.object("<< \(link) /Rect [80 440 200 460] /Dest (named) >>"),
            23: RawPDF.object("<< \(link) /Rect [80 410 200 430] /Dest [7 0 R /XYZ 0 700 0] >>"),
            24: RawPDF.object("<< /Type /Annot /Subtype /Highlight /Rect [80 590 300 630] /QuadPoints [80 630 300 630 80 590 300 590] /C [1 1 0] /P 5 0 R >>"),
            25: RawPDF.object("<< /Type /Annot /Subtype /Text /Rect [400 590 420 610] /Contents (reply) /P 3 0 R /IRT 26 0 R >>"),
            26: RawPDF.object("<< /Type /Annot /Subtype /Text /Rect [400 590 420 610] /Contents (SECRETNOTE) /P 5 0 R >>"),
            27: RawPDF.object("<< \(link) /Rect [80 500 200 520] /Dest [3 0 R /Fit] >>"),
            30: RawPDF.object("<< /T (group) /Kids [31 0 R 32 0 R] >>"),
            31: RawPDF.object("<< /Type /Annot /Subtype /Widget /FT /Tx /T (kept) /V (KEPTVALUE) /Rect [80 300 300 330] /F 4 /P 3 0 R /Parent 30 0 R /DA (/F1 12 Tf 0 g) >>"),
            32: RawPDF.object("<< /Type /Annot /Subtype /Widget /FT /Tx /T (gone) /V (SECRETVALUE) /Rect [80 300 300 330] /F 4 /P 5 0 R /Parent 30 0 R /DA (/F1 12 Tf 0 g) >>"),
            40: RawPDF.object("<< /Type /Outlines /First 41 0 R /Last 43 0 R /Count 3 >>"),
            41: RawPDF.object("<< /Title (One) /Parent 40 0 R /Next 42 0 R /Dest [3 0 R /Fit] >>"),
            42: RawPDF.object("<< /Title (SECRETCHAPTER) /Parent 40 0 R /Prev 41 0 R /Next 43 0 R /Dest [5 0 R /Fit] /First 44 0 R /Last 44 0 R /Count 1 >>"),
            43: RawPDF.object("<< /Title (Four) /Parent 40 0 R /Prev 42 0 R /Dest [10 0 R /Fit] >>"),
            44: RawPDF.object("<< /Title (Three) /Parent 42 0 R /Dest [7 0 R /Fit] >>"),
            50: RawPDF.object("<< /Type /StructTreeRoot /K [51 0 R 52 0 R] /ParentTree << /Nums [0 [51 0 R] 1 [52 0 R]] >> >>"),
            51: RawPDF.object("<< /Type /StructElem /S /P /P 50 0 R /Pg 3 0 R /K 0 /ActualText (one) >>"),
            52: RawPDF.object("<< /Type /StructElem /S /P /P 50 0 R /Pg 5 0 R /K 0 /ActualText (SECRETACTUAL) >>"),
        ])
    }

    private func open(savesInBackground: Bool = false) async throws -> (ReaderModel, PDFView, URL) {
        let url = try MarkupFixture.write(Self.tangled(), named: "Tangled.pdf", in: folder)
        let (model, view) = await MarkupFixture.open(url, savesInBackground: savesInBackground)
        model.recovery = nil
        return (model, view, url)
    }

    private func words(_ document: PDFDocument?) -> [String] {
        guard let document else { return [] }
        return (0..<document.pageCount).map { index in
            let text = document.page(at: index)?.string ?? ""
            return (1...4).first { text.contains("PAGE\($0)WORD") }.map(String.init) ?? "-"
        }
    }

    /// Where each link of the document leads: "host>target", by the words on the pages.
    private func links(_ document: PDFDocument?) -> [String] {
        guard let document else { return [] }
        let names = words(document)
        return (0..<document.pageCount).flatMap { index in
            (document.page(at: index)?.annotations ?? []).filter { $0.type == "Link" }.map { link in
                let target = PDFOperations.linkDestination(of: link)?.page.map(document.index(for:)) ?? NSNotFound
                return "\(names[index])>\(names.indices.contains(target) ? names[target] : "?")"
            }
        }.sorted()
    }

    private func contents(_ document: PDFDocument?) -> [String] {
        guard let document, let root = document.outlineRoot else { return [] }
        let names = words(document)
        func list(_ item: PDFOutline) -> [String] {
            (0..<item.numberOfChildren).compactMap { item.child(at: $0) }.flatMap { child in
                ["\(child.label ?? "")>\(child.destination?.page.map(document.index(for:)).map { names.indices.contains($0) ? names[$0] : "?" } ?? "?")"] + list(child)
            }
        }
        return list(root)
    }

    private let allLinks = ["1>2", "1>2", "1>2", "1>3", "3>1"]
    private let allContents = ["One>1", "SECRETCHAPTER>2", "Three>3", "Four>4"]

    // MARK: Nothing of the other pages

    @Test func theScannerFindsTheSecretInAFileThatHasIt() throws {
        let written = try #require(PDFDocument(data: Self.tangled())?.dataRepresentation())
        for word in ["PAGE2WORD", "SECRETNOTE", "SECRETVALUE", "SECRETCHAPTER"] {
            #expect(RedactionTests.contains(word, inFile: written), "\(word)")
        }
    }

    @Test func extractedPagesCarryNothingOfTheOthers() async throws {
        let store = DocumentStore(directory: folder.appending(path: "Library"), linksFile: folder.appending(path: "links.json"), copyRoots: [])
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let (model, _, url) = try await open()

        let fromReader = try await model.extract([0, 2], into: store)
        let fromTools = try await store.extractPages(from: url, pages: [0, 2]).url
        let part = try #require(try await store.split(url, into: [[0, 2], [1, 3]], password: nil).first).url
        for file in [fromReader, fromTools, part] {
            let data = try Data(contentsOf: file)
            #expect(!RedactionTests.contains("SECRET", inFile: data) && !RedactionTests.contains("PAGE2WORD", inFile: data))
            #expect(!RedactionTests.contains("PAGE4WORD", inFile: data))
            let document = try #require(PDFDocument(data: data))
            #expect(words(document) == ["1", "3"])
            #expect(links(document) == ["1>3", "3>1"], "links between the pages still work, the others are gone")
            #expect(RedactionTests.contains("KEPTVALUE", inFile: data))
        }
    }

    @Test func aDeletedPageLeavesNothingBehindAndUndoBringsItAllBack() async throws {
        let (model, _, url) = try await open()
        model.deletePages([1])

        let data = try Data(contentsOf: url)
        #expect(!RedactionTests.contains("SECRET", inFile: data) && !RedactionTests.contains("PAGE2WORD", inFile: data))
        for document in [model.document, PDFDocument(data: data)] {
            #expect(words(document) == ["1", "3", "4"])
            #expect(links(document) == ["1>3", "3>1"])
            #expect(contents(document) == ["One>1", "Three>3", "Four>4"])
        }
        #expect(model.outline.map(\.label) == ["One", "Three", "Four"] && model.pageCount == 3)

        model.undo()
        for document in [model.document, PDFDocument(url: url)] {
            #expect(words(document) == ["1", "2", "3", "4"])
            #expect(links(document) == allLinks)
            #expect(contents(document) == allContents)
            let fields = FormFields.widgets(in: try #require(document)).compactMap(FormFields.value(of:))
            #expect(fields == [.text("KEPTVALUE"), .text("SECRETVALUE")])
        }

        model.redo()
        #expect(!RedactionTests.contains("SECRET", inFile: try Data(contentsOf: url)))
        #expect(links(PDFDocument(url: url)) == ["1>3", "3>1"])
    }

    @Test func mergingAndRemovingThePasswordKeepLinks() async throws {
        let merged = try PDFOperations.merge([("A", MarkupFixture.textPDF(["First"])), ("B", Self.tangled())])
        let again = PDFDocument(data: try #require(merged.dataRepresentation()))
        #expect(words(again) == ["-", "1", "2", "3", "4"] && links(again) == allLinks)

        let plain = try PDFOperations.unencrypted(try #require(PDFDocument(data: Self.tangled())))
        #expect(links(PDFDocument(data: try #require(plain.dataRepresentation()))) == allLinks)
    }

    // MARK: Undo and saving

    @Test func pageChangesKeepTheEarlierHistory() async throws {
        let (model, _, url) = try await open()
        func order() -> [String] { words(PDFDocument(url: url)) }
        let comment = try #require(model.addComment(at: CGPoint(x: 150, y: 300), text: "Before"))
        let host = try #require(comment.page)

        model.rotatePages([0], by: 90)
        #expect(PDFDocument(url: url)?.page(at: 0)?.rotation == 90, "saved as it is made")
        model.movePage(from: 0, to: 3)
        #expect(order() == ["2", "3", "4", "1"])
        #expect(links(PDFDocument(url: url)) == allLinks, "links follow a page that moved")
        #expect(contents(PDFDocument(url: url)) == allContents)
        model.duplicatePages([0, 1])
        #expect(order() == ["2", "2", "3", "3", "4", "1"])
        #expect(links(PDFDocument(url: url)) == ["1>2", "1>2", "1>2", "1>3", "3>1", "3>1"], "a copied page has its links too")
        model.insertBlankPage(at: 6)
        #expect(order().count == 7)
        model.deletePages([0, 1, 2, 3])
        #expect(order() == ["4", "1", "-"])

        for expected in [7, 6, 4] {
            model.undo()
            #expect(PDFDocument(url: url)?.pageCount == expected)
        }
        #expect(order() == ["2", "3", "4", "1"])
        model.undo()
        #expect(order() == ["1", "2", "3", "4"] && links(PDFDocument(url: url)) == allLinks)
        model.undo()
        #expect(PDFDocument(url: url)?.page(at: 0)?.rotation == 0)
        #expect(host.annotations.contains { $0 === comment })
        model.undo()
        #expect(!host.annotations.contains { $0 === comment } && !model.canUndo, "the mark made before the page changes can still be undone")

        for _ in 0..<6 { model.redo() }
        #expect(order() == ["4", "1", "-"] && !model.canRedo)
        #expect(contents(PDFDocument(url: url)) == ["One>1", "Four>4"])
    }

    @Test func theLastPageCannotBeDeletedAndNoChangeIsNoStep() async throws {
        let (model, _, _) = try await open()
        model.deletePages([0, 1, 2, 3])
        model.rotatePages([], by: 90)
        model.movePage(from: 2, to: 2)
        #expect(model.pageCount == 4 && !model.canUndo)
    }

    @Test func aFieldTypedOnAPageThatIsDeletedComesBackWithIt() async throws {
        let (model, _, url) = try await open()
        let document = try #require(model.document)
        let widget = try #require(FormFields.widgets(in: document).last)
        #expect(FormFields.set(widget, value: .text("Typed")))
        model.deletePages([1])
        model.undo()
        #expect(FormFields.widgets(in: try #require(PDFDocument(url: url))).last.flatMap(FormFields.value(of:)) == .text("Typed"))
    }

    @Test func copiedPagesKeepWhatWasDrawnOnThem() async throws {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["", ""]), named: "Sign.pdf", in: folder)
        let (model, view) = await MarkupFixture.open(url)
        let first = try #require(model.document?.page(at: 0))
        let shown = view.convert(first.bounds(for: .cropBox), from: first)
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: shown.minX + 40, y: shown.minY + 40, width: 150, height: 60))
        model.addWatermark(.init(text: "DRAFT", opacity: 1))
        let drawn = MarkupFixture.darkCount(try #require(PageImage.image(of: first, dpi: 72)))
        model.duplicatePages([0])
        let copy = try #require(PDFDocument(url: url)?.page(at: 1))
        #expect(copy.annotations.allSatisfy { Annotations.isOurs($0) } && copy.annotations.contains(where: Annotations.isPageStamp))
        #expect(abs(MarkupFixture.darkCount(try #require(PageImage.image(of: copy, dpi: 72))) - drawn) < 200)
        let document = try #require(model.document)
        let extracted = try #require(try PDFOperations.extract([0], from: document).dataRepresentation())
        let page = try #require(PDFDocument(data: extracted)?.page(at: 0))
        #expect(abs(MarkupFixture.darkCount(try #require(PageImage.image(of: page, dpi: 72))) - drawn) < 200)
    }

    /// PDFView crashes in its layout when pages change under it after a search.
    @Test func pagesCanChangeAfterASearch() async throws {
        let (model, view, _) = try await open()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let host = UIViewController()
        host.view.addSubview(view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        let found = try #require(model.document).findString("WORD", withOptions: [])
        #expect(found.count == 4)
        view.highlightedSelections = found
        view.go(to: found[3])
        view.layoutIfNeeded()
        model.deletePages([3])
        view.layoutIfNeeded()
        model.movePage(from: 0, to: 2)
        view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.document === model.document && model.pageCount == 3 && model.pageIndex < 3)
        model.undo()
        model.undo()
        view.layoutIfNeeded()
        #expect(words(model.document) == ["1", "2", "3", "4"])
    }

    // MARK: Pages that can't be read

    private nonisolated final class Damaged: PDFDocument {
        override func page(at index: Int) -> PDFPage? { index == 1 ? nil : super.page(at: index) }
    }

    @Test func aPageThatCannotBeReadIsAnError() throws {
        let document = try #require(Damaged(data: MarkupFixture.textPDF(["One", "Two", "Three"])))
        #expect(throws: PDFoundryError.unreadablePage(2)) { try PDFOperations.extract([0, 1], from: document) }
        #expect(throws: PDFoundryError.unreadablePage(2)) { try PDFOperations.unencrypted(document) }
        #expect(throws: PDFoundryError.unreadablePage(2)) { try PDFOperations.copyPages([0, 1, 2], of: document, into: PDFDocument()) }
        #expect(try PDFOperations.extract([0, 2], from: document).pageCount == 2)
    }
}
