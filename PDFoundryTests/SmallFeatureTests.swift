import PDFKit
import Testing
#if os(iOS)
import UIKit
#else
import AppKit
#endif
@testable import PDFoundry

/// Redo, Contents (outline), Document Info, pinned files and cropping.
@MainActor
struct SmallFeatureTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("SmallFeatureTests")
    }

    private func open(_ data: Data = MarkupFixture.textPDF(["First page", "Second page"])) async throws -> (ReaderModel, PDFView, URL) {
        let url = try MarkupFixture.write(data, named: "Doc.pdf", in: folder)
        let (model, view) = await MarkupFixture.open(url)
        model.recovery = Recovery(folder: folder.appending(path: "Recovery"))
        return (model, view, url)
    }

    private func sign(_ model: ReaderModel, y: CGFloat = 300) {
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: 80, y: y, width: 150, height: 60))
    }

    private func savedAnnotations(_ url: URL) -> Int {
        PDFDocument(url: url)?.page(at: 0)?.annotations.count ?? -1
    }

    // MARK: Redo

    @Test func redoPutsBackWhatUndoTookAndSaves() async throws {
        let (model, _, url) = try await open()
        #expect(!model.canRedo)
        sign(model)
        sign(model, y: 450)
        model.undo()
        model.undo()
        #expect(model.canRedo)
        #expect(!model.canUndo)
        #expect(savedAnnotations(url) == 0)

        model.redo()
        #expect(savedAnnotations(url) == 1, "each redo is saved")
        model.redo()
        #expect(savedAnnotations(url) == 2)
        #expect(!model.canRedo)
        #expect(model.canUndo)

        model.undo()
        #expect(savedAnnotations(url) == 1, "undo after redo works too")
    }

    @Test func aNewEditClearsRedo() async throws {
        let (model, _, _) = try await open()
        sign(model)
        model.undo()
        #expect(model.canRedo)
        sign(model, y: 450)
        #expect(!model.canRedo)
    }

    @Test func redoOfMovesDeletesAndCommentEdits() async throws {
        let (model, view, _) = try await open()
        let page = try #require(model.document?.page(at: 0))
        sign(model)
        let mark = try #require(page.annotations.first)
        let start = mark.bounds
        model.selectedAnnotation = AnnotationSelection(annotation: mark, page: page)
        model.moveSelected(toViewRect: view.convert(start, from: page).offsetBy(dx: 30, dy: 0))
        let moved = mark.bounds
        model.undo()
        #expect(mark.bounds == start)
        model.redo()
        #expect(mark.bounds == moved)

        model.selectedAnnotation = AnnotationSelection(annotation: mark, page: page)
        model.deleteSelectedAnnotation()
        #expect(page.annotations.isEmpty)
        model.undo()
        #expect(page.annotations.count == 1)
        model.redo()
        #expect(page.annotations.isEmpty)

        let comment = try #require(model.addComment(at: CGPoint(x: 150, y: 300), text: "One"))
        model.updateComment(comment, text: "Two")
        model.undo()
        #expect(comment.contents == "One")
        model.redo()
        #expect(comment.contents == "Two")
    }

    @Test func organizingPagesClearsRedo() async throws {
        let (model, _, _) = try await open()
        sign(model)
        model.undo()
        model.pagesDidChange()
        #expect(!model.canRedo)
    }

    // MARK: Outline

    /// A document PDFKit itself built and wrote, with `attributes`: PDFKit writes the document information and the
    /// outline of such a document, and keeps both when a document read from it is saved again.
    private func builtPDF(pages: [String], attributes: [AnyHashable: Any] = [:], outline: ((PDFDocument) throws -> PDFOutline)? = nil) throws -> Data {
        let document = PDFDocument()
        for (index, text) in pages.enumerated() {
            let page = try #require(PDFDocument(data: MarkupFixture.textPDF([text]))?.page(at: 0))
            document.insert(page, at: index)
        }
        document.documentAttributes = attributes
        if let outline { document.outlineRoot = try outline(document) }
        return try #require(document.dataRepresentation())
    }

    private func outlinedPDF() throws -> Data {
        try builtPDF(pages: ["One", "Two", "Three"]) { document in
            let root = PDFOutline()
            let chapter = PDFOutline()
            chapter.label = "Chapter 1"
            chapter.destination = PDFDestination(page: try #require(document.page(at: 0)), at: .zero)
            let section = PDFOutline()
            section.label = "Section 1.1"
            section.destination = PDFDestination(page: try #require(document.page(at: 1)), at: .zero)
            chapter.insertChild(section, at: 0)
            let appendix = PDFOutline()
            appendix.label = "Appendix"
            appendix.destination = PDFDestination(page: try #require(document.page(at: 2)), at: .zero)
            root.insertChild(chapter, at: 0)
            root.insertChild(appendix, at: 1)
            return root
        }
    }

    @Test func theOutlineIsReadWithItsPages() async throws {
        let (model, _, _) = try await open(try outlinedPDF())
        let entries = model.outline
        #expect(entries.map(\.label) == ["Chapter 1", "Appendix"])
        #expect(entries.map(\.pageIndex) == [0, 2])
        #expect(entries.first?.children?.map(\.label) == ["Section 1.1"])
        #expect(entries.first?.children?.first?.pageIndex == 1)
        #expect(entries.last?.children == nil)
    }

    @Test func theOutlineSurvivesASave() async throws {
        let (model, _, url) = try await open(try outlinedPDF())
        sign(model)
        #expect(PDFDocument(url: url)?.outlineRoot?.numberOfChildren == 2)
    }

    @Test func noOutlineMeansNoContents() async throws {
        let (model, _, _) = try await open()
        #expect(model.outline.isEmpty)
    }

    // MARK: Document Info

    @Test func infoRoundTripKeepsOtherKeys() async throws {
        let (model, _, url) = try await open(try builtPDF(pages: ["One"], attributes: [
            PDFDocumentAttribute.titleAttribute: "Old title",
            PDFDocumentAttribute.creatorAttribute: "Some App",
            PDFDocumentAttribute.subjectAttribute: "Old subject",
        ]))
        #expect(model.info.title == "Old title")

        model.setInfo(DocumentInfo.Editable(title: "Lease", author: "Fahed", subject: "", keywords: "rent, flat"))

        let saved = try #require(PDFDocument(url: url))
        let attributes = saved.documentAttributes ?? [:]
        #expect(attributes[PDFDocumentAttribute.titleAttribute] as? String == "Lease")
        #expect(attributes[PDFDocumentAttribute.authorAttribute] as? String == "Fahed")
        #expect(attributes[PDFDocumentAttribute.subjectAttribute] == nil, "an empty field removes the key")
        #expect(attributes[PDFDocumentAttribute.creatorAttribute] as? String == "Some App", "other keys are kept")
        let keywords = attributes[PDFDocumentAttribute.keywordsAttribute]
        #expect((keywords as? [String]) == ["rent", "flat"] || (keywords as? String)?.contains("rent") == true)

        model.undo()
        #expect(model.info.title == "Old title")
        #expect(model.info.subject == "Old subject")
        model.redo()
        #expect(model.info.title == "Lease")
    }

    /// PDFKit leaves title and author out when it writes a PDF that was read without an information dictionary.
    @Test func infoIsKeptForAFileThatHadNoInformationDictionary() async throws {
        let (model, _, url) = try await open()
        model.setInfo(DocumentInfo.Editable(title: "Lease", author: "Fahed", subject: "", keywords: ""))
        let saved = try #require(PDFDocument(url: url))
        #expect(saved.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Lease")
        #expect(saved.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == "Fahed")
    }

    @Test func infoDescribesTheFile() async throws {
        let (model, _, _) = try await open()
        let info = model.info
        #expect(info.fileName == "Doc.pdf")
        #expect(info.pageCount == 2)
        #expect(info.pageSize == CGSize(width: 612, height: 792))
        #expect(info.fileSize > 0)
    }

    // MARK: Crop

    @Test func cropMathOnUnrotatedPages() {
        let media = CGRect(x: 0, y: 0, width: 600, height: 800)
        // The top half of the page as shown.
        let rect = CropMath.pageRect(fromDisplay: CGRect(x: 0, y: 0, width: 1, height: 0.5), mediaBox: media, rotation: 0)
        #expect(rect == CGRect(x: 0, y: 400, width: 600, height: 400))
        let back = CropMath.displayRect(fromPage: rect, mediaBox: media, rotation: 0)
        #expect(back == CGRect(x: 0, y: 0, width: 1, height: 0.5))
    }

    @Test func cropMathOnRotatedPages() {
        let media = CGRect(x: 0, y: 0, width: 600, height: 800)
        let topHalf = CGRect(x: 0, y: 0, width: 1, height: 0.5)
        // Turned a quarter clockwise, the page's left edge is at the top of the screen.
        #expect(CropMath.pageRect(fromDisplay: topHalf, mediaBox: media, rotation: 90) == CGRect(x: 0, y: 0, width: 300, height: 800))
        #expect(CropMath.pageRect(fromDisplay: topHalf, mediaBox: media, rotation: 180) == CGRect(x: 0, y: 0, width: 600, height: 400))
        #expect(CropMath.pageRect(fromDisplay: topHalf, mediaBox: media, rotation: 270) == CGRect(x: 300, y: 0, width: 300, height: 800))
        // The left third as shown on a page turned a quarter clockwise is the bottom third of the page.
        let leftThird = CGRect(x: 0, y: 0, width: 0.25, height: 1)
        #expect(CropMath.pageRect(fromDisplay: leftThird, mediaBox: media, rotation: 90) == CGRect(x: 0, y: 0, width: 600, height: 200))
        for rotation in [0, 90, 180, 270] {
            let display = CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.25)
            let page = CropMath.pageRect(fromDisplay: display, mediaBox: media, rotation: rotation)
            let back = CropMath.displayRect(fromPage: page, mediaBox: media, rotation: rotation)
            #expect(abs(back.minX - display.minX) < 0.0001 && abs(back.height - display.height) < 0.0001, "rotation \(rotation)")
        }
    }

    @Test func cropIsClampedToTheMediaBox() {
        let media = CGRect(x: 10, y: 20, width: 600, height: 800)
        let rect = CropMath.pageRect(fromDisplay: CGRect(x: -0.2, y: -0.2, width: 2, height: 2), mediaBox: media, rotation: 0)
        #expect(rect == media)
    }

    @Test func cropSetsTheCropBoxOnRotatedPagesAndResets() async throws {
        let (model, _, url) = try await open(MarkupFixture.textPDF(["One", "Two", "Three"], rotation: 90))
        let topHalf = CGRect(x: 0, y: 0, width: 1, height: 0.5)

        model.crop(pages: [1], toDisplay: topHalf)

        let saved = try #require(PDFDocument(url: url))
        #expect(saved.page(at: 1)?.bounds(for: .cropBox) == CGRect(x: 0, y: 0, width: 306, height: 792))
        #expect(saved.page(at: 0)?.bounds(for: .cropBox) == CGRect(x: 0, y: 0, width: 612, height: 792), "other pages untouched")

        model.undo()
        #expect(model.document?.page(at: 1)?.bounds(for: .cropBox) == CGRect(x: 0, y: 0, width: 612, height: 792))
        model.redo()
        #expect(model.document?.page(at: 1)?.bounds(for: .cropBox) == CGRect(x: 0, y: 0, width: 306, height: 792))

        model.crop(pages: [0, 1, 2], toDisplay: topHalf)
        model.resetCrop(pages: [0, 1, 2])
        let reset = try #require(PDFDocument(url: url))
        for index in 0..<3 {
            #expect(reset.page(at: index)?.bounds(for: .cropBox) == CGRect(x: 0, y: 0, width: 612, height: 792))
        }
    }

    // MARK: Pins

    #if os(iOS)
    private func makeStore() throws -> (DocumentStore, URL, URL) {
        let library = folder.appending(path: "Library")
        let elsewhere = folder.appending(path: "Elsewhere")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let store = DocumentStore(directory: library, linksFile: folder.appending(path: "opened.json"), copyRoots: [],
                                  pinsFile: folder.appending(path: "pins.json"))
        return (store, library, elsewhere)
    }

    @Test func pinsComeFirstInPinOrderAndSurviveARestart() async throws {
        let (store, library, elsewhere) = try makeStore()
        for name in ["A", "B", "C"] {
            _ = try MarkupFixture.write(MarkupFixture.textPDF([name]), named: "\(name).pdf", in: library)
        }
        let outside = try MarkupFixture.write(MarkupFixture.textPDF(["Out"]), named: "Out.pdf", in: elsewhere)
        try await store.open([outside])
        await store.refresh()

        let byName = Dictionary(uniqueKeysWithValues: store.items.map { ($0.name, $0) })
        store.pin(try #require(byName["C"]))
        store.pin(try #require(byName["Out"]))
        store.pin(try #require(byName["A"]))
        #expect(store.pinnedItems(in: store.sorted(.name, matching: "")).map(\.name) == ["C", "Out", "A"])
        #expect(store.unpinnedItems(in: store.sorted(.name, matching: "")).map(\.name) == ["B"])

        store.unpin(try #require(byName["Out"]))
        #expect(store.pinnedItems(in: store.items).map(\.name) == ["C", "A"])

        let again = DocumentStore(directory: library, linksFile: folder.appending(path: "opened.json"), copyRoots: [],
                                  pinsFile: folder.appending(path: "pins.json"))
        await again.refresh()
        #expect(again.pinnedItems(in: again.items).map(\.name) == ["C", "A"])
    }

    @Test func aPinGoesWithItsFile() async throws {
        let (store, library, _) = try makeStore()
        _ = try MarkupFixture.write(MarkupFixture.textPDF(["A"]), named: "A.pdf", in: library)
        _ = try MarkupFixture.write(MarkupFixture.textPDF(["B"]), named: "B.pdf", in: library)
        await store.refresh()
        let a = try #require(store.items.first { $0.name == "A" })
        let b = try #require(store.items.first { $0.name == "B" })
        store.pin(a)
        store.pin(b)
        await store.delete([a])
        #expect(store.pinnedItems(in: store.items).map(\.name) == ["B"])

        try await store.rename(b, to: "Bee")
        #expect(store.pinnedItems(in: store.items).map(\.name) == ["Bee"], "a renamed document stays pinned")
        try? FileManager.default.removeItem(at: library.appending(path: "Bee.pdf"))
        await store.refresh()
        #expect(store.pinned.isEmpty)
    }
    #endif
}

