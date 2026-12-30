import PDFKit
import PencilKit
import SwiftUI
import Testing
import UIKit
@testable import PDFoundry

/// Going to a page, coming back to the last one, links, the markup tool, drawing over pages, and the pages' place between the
/// bars.
@MainActor
struct ReaderNavigationTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("ReaderNavigationTests")
    }

    private func file(_ pages: Int, size: CGSize = CGSize(width: 612, height: 792), name: String = "Doc.pdf") throws -> URL {
        try MarkupFixture.write(MarkupFixture.textPDF((1...pages).map { "Page \($0)" }, size: size), named: name, in: folder)
    }

    /// The reader's page view on screen, under bars of the usual height.
    private func onScreen(_ model: ReaderModel, _ check: (ReaderPDFView) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: PDFKitView(model: model, horizontal: false, barHeight: 62).ignoresSafeArea())
        host.additionalSafeAreaInsets.top = 54
        window.rootViewController = host
        window.makeKeyAndVisible()
        // On a slow Mac the view gets its size, and with that its first page, later.
        try await wait { (model.pdfView as? ReaderPDFView).map { $0.start == nil } ?? false }
        try await Task.sleep(for: .milliseconds(600))
        try await check(try #require(model.pdfView as? ReaderPDFView))
    }

    /// Waits until something is true, ten seconds at most. What it was waiting for is checked after it.
    private func wait(until isTrue: () -> Bool) async throws {
        for _ in 0..<200 where !isTrue() { try await Task.sleep(for: .milliseconds(50)) }
    }

    @Test(arguments: 1...4)
    func theFirstPageStartsBelowTheNavigationBar(pages: Int) async throws {
        let model = ReaderModel(url: try file(pages, size: CGSize(width: 842, height: 595)), savesInBackground: false)
        await model.load()
        try await onScreen(model) { view in
            let page = try #require(model.document?.page(at: 0))
            let frame = view.convert(page.bounds(for: .cropBox), from: page)
            #expect(view.safeAreaInsets.top > 60)
            #expect(frame.minY >= view.clearArea.minY - 1 && frame.maxY <= view.clearArea.maxY, "\(frame) in \(view.clearArea)")
            #expect(model.pageIndex == 0)
            if pages == 1 { #expect(abs(frame.midY - view.clearArea.midY) < 16, "a single page is in the middle: \(frame) in \(view.clearArea)") }
        }
    }

    @Test(arguments: [(3, 3), (99, 4)])
    func theDocumentOpensOnThePageLastRead(saved: Int, shown: Int) async throws {
        let model = ReaderModel(url: try file(5), savesInBackground: false)
        model.startIndex = saved
        await model.load()
        try await onScreen(model) { view in
            try await wait { model.pageIndex == shown }
            #expect(model.pageIndex == shown)
            let page = try #require(model.document?.page(at: shown))
            let frame = view.convert(page.bounds(for: .cropBox), from: page)
            #expect(frame.minY >= view.clearArea.minY - 1 && frame.minY < view.clearArea.midY)
            #expect(model.go(toPage: 1) && model.pageIndex == 1)
            #expect(!model.go(toPage: 5) && model.pageIndex == 1)
        }
    }

    @Test func aPageNumberIsReadAndChecked() {
        #expect(GoToPageSheet.index(for: " 3 ", of: 12) == 2)
        #expect(GoToPageSheet.index(for: "٣", of: 12) == 2)
        #expect(GoToPageSheet.index(for: "12", of: 12) == 11)
        for wrong in ["0", "13", "-1", "", "x"] { #expect(GoToPageSheet.index(for: wrong, of: 12) == nil) }
    }

    @Test func theLastPageIsKeptForEachDocument() async throws {
        let library = folder.appending(path: "Library"), elsewhere = folder.appending(path: "Elsewhere")
        for place in [library, elsewhere] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        func store() -> DocumentStore {
            DocumentStore(directory: library, linksFile: folder.appending(path: "opened.json"), copyRoots: [], pinsFile: folder.appending(path: "pins.json"))
        }
        let a = try MarkupFixture.write(MarkupFixture.textPDF(["A", "B"]), named: "A.pdf", in: library)
        let outside = try MarkupFixture.write(MarkupFixture.textPDF(["A", "B"]), named: "Out.pdf", in: elsewhere)
        let first = store()
        try await first.open([outside])
        #expect(first.lastPage(of: a) == 0)
        first.setLastPage(7, of: a)
        first.setLastPage(1, of: outside)
        let second = store()
        await second.refresh()
        #expect(second.lastPage(of: a) == 7 && second.lastPage(of: outside) == 1)
        let kept = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: folder.appending(path: "LastPages.json")))
        #expect(kept.count == 2, "only the page numbers")

        try await second.rename(try #require(second.items.first { $0.name == "A" }), to: "Bee")
        #expect(second.lastPage(of: library.appending(path: "Bee.pdf")) == 7, "a renamed document keeps its page")
        await second.delete(second.items.filter { $0.name == "Bee" })
        _ = try MarkupFixture.write(MarkupFixture.textPDF(["New"]), named: "Bee.pdf", in: library)
        await second.refresh()
        #expect(second.lastPage(of: library.appending(path: "Bee.pdf")) == 0, "a new document of that name starts on page 1")
    }

    // MARK: Links

    @Test func onlyWebAndMailLinksAreOffered() async throws {
        let (model, _) = await MarkupFixture.open(try file(2))
        for address in ["https://example.com/a?b=c", "HTTP://example.com", "mailto:someone@example.com"] {
            model.tapped(link: try #require(URL(string: address)))
            #expect(model.tappedLink?.absoluteString == address)
            model.tappedLink = nil
        }
        for address in ["file:///etc/passwd", "tel:123", "javascript:alert(1)", "shortcuts://run", "page.html"] {
            model.tapped(link: try #require(URL(string: address)))
            #expect(model.tappedLink == nil, "\(address)")
        }
    }

    @Test func linksRestWhileAToolIsOn() async throws {
        let (model, _) = await MarkupFixture.open(try file(2))
        let link = try #require(URL(string: "https://example.com"))
        model.beginShape(.line, color: .black)
        model.tapped(link: link)
        #expect(model.tappedLink == nil && !model.followsLinks)
        model.cancelMode()
        model.beginRedaction()
        model.tapped(link: link)
        #expect(model.tappedLink == nil)
        model.toolMode = .none
        #expect(model.followsLinks)
    }

    // MARK: Markup tool

    private func paragraph() async throws -> (ReaderModel, PDFView, PDFPage, URL) {
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [4 0 R] /Count 1 >>",
                       "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
                       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 5 0 R /Resources << /Font << /F1 3 0 R >> >> >>"]
        let lines = ["The first line of it", "the second one", "and the third line here"]
        let content = lines.enumerated().map { "BT /F1 20 Tf 90 \(600 - $0 * 40) Td (\($1)) Tj ET" }.joined(separator: "\n")
        objects.append("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream")
        let url = try MarkupFixture.write(Data(FormFixture.assemble(objects).utf8), named: "Paragraph.pdf", in: folder)
        let (model, view) = await MarkupFixture.open(url)
        return (model, view, try #require(model.document?.page(at: 0)), url)
    }

    @Test(arguments: [PDFAnnotationSubtype.highlight, .underline, .strikeOut])
    func markupOverSeveralLinesIsOneMark(type: PDFAnnotationSubtype) async throws {
        let (model, view, page, url) = try await paragraph()
        view.currentSelection = page.selection(for: page.bounds(for: .cropBox))
        model.markup(type, color: .systemRed)
        #expect(page.annotations.count == 1)
        let saved = try #require(PDFDocument(url: url)?.page(at: 0)?.annotations.first)
        let lines = Annotations.lines(of: saved)
        #expect(lines.count == 3)
        #expect(lines.allSatisfy { saved.bounds.insetBy(dx: -1, dy: -1).contains($0) && $0.height < 40 })
        #expect(abs(lines[0].minX - 90) < 3 && lines[0].contains(CGPoint(x: 120, y: 606)))

        let gap = CGPoint(x: 100, y: lines[0].minY - (lines[0].minY - lines[1].maxY) / 2)
        if lines[0].minY - lines[1].maxY > 13 { #expect(Annotations.mark(at: gap, on: page) == nil, "between the lines is not the mark") }
        #expect(Annotations.mark(at: CGPoint(x: lines[1].midX, y: lines[1].midY), on: page) != nil)
        model.selectedAnnotation = AnnotationSelection(annotation: page.annotations[0], page: page)
        model.deleteSelectedAnnotation()
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.isEmpty == true, "deleted as one")
    }

    @Test func withNothingSelectedTheToolStaysOnAndMarksWhatIsDraggedOver() async throws {
        let (model, view, page, _) = try await paragraph()
        model.toolMode = .markup
        model.markup(.underline, color: .systemRed)
        #expect(model.mode == .marking && model.dragsBoxes)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { view.convert(CGPoint(x: x, y: y), from: page) }
        model.finishMarker(from: point(92, 606), to: point(150, 566))
        #expect(page.annotations.count == 1 && Annotations.lines(of: page.annotations[0]).count == 2)
        #expect(model.mode == .marking, "on for the next one")
        model.finishMarker(from: point(300, 200), to: point(400, 150))
        #expect(page.annotations.count == 1 && model.hint != nil, "nothing far away is marked")
        model.undo()
        #expect(page.annotations.isEmpty && model.mode == .marking)
        model.cancelMode()
        #expect(model.mode == .reading && model.toolMode == .markup)
    }

    // MARK: Drawing

    @Test func aDrawingOverTwoPagesIsAMarkOnEach() async throws {
        let (model, view) = await MarkupFixture.open(try file(3, size: CGSize(width: 842, height: 400)))
        let first = try #require(model.document?.page(at: 0)), second = try #require(model.document?.page(at: 1))
        model.beginDrawing()
        // Drawn at twice the size, then zoomed out: the strokes are in their own space.
        model.drawingTransform = CGAffineTransform(scaleX: 0.5, y: 0.5)
        func stroke(on page: PDFPage) -> PKStroke {
            let start = view.convert(CGPoint(x: 200, y: 200), from: page), end = view.convert(CGPoint(x: 400, y: 200), from: page)
            return MarkupFixture.stroke(from: CGPoint(x: start.x * 2, y: start.y * 2), to: CGPoint(x: end.x * 2, y: end.y * 2))
        }
        model.drawing = PKDrawing(strokes: [stroke(on: first), stroke(on: second)])
        model.commitDrawing()
        for page in [first, second] {
            #expect(page.annotations.count == 1)
            let bounds = try #require(page.annotations.first).bounds
            #expect(abs(bounds.midX - 300) < 8 && abs(bounds.midY - 200) < 8 && abs(bounds.width - 200) < 40, "\(bounds)")
        }
        model.undo()
        #expect(first.annotations.isEmpty && second.annotations.isEmpty, "one Undo step")
    }

    // MARK: VoiceOver

    @Test func marksMoveAndResizeWithoutADrag() async throws {
        let (model, _) = await MarkupFixture.open(try file(1))
        let page = try #require(model.document?.page(at: 0))
        model.beginPlacing(signature: MarkupFixture.signature)
        let size = CGSize(width: 390, height: 800)
        model.layPlacement(in: size)
        let start = try #require(model.placement?.rect)
        model.nudgePlacement(Nudge.up.delta(20), in: size)
        model.nudgePlacement(factor: Nudge.larger.factor, in: size)
        let moved = try #require(model.placement?.rect)
        #expect(abs(moved.midY - (start.midY - 20)) < 0.5 && abs(moved.width - start.width * 1.25) < 0.5)
        #expect(model.spokenPlace(of: moved).contains("% from the left"))
        model.commitPlacement()

        let mark = try #require(page.annotations.first), before = mark.bounds
        model.selectedAnnotation = AnnotationSelection(annotation: mark, page: page)
        model.nudgeSelected(Nudge.right.delta(20))
        #expect(mark.bounds.minX > before.minX)
        model.undo()
        #expect(mark.bounds == before)
    }

    @Test func formFieldsAreSpokenWithTheirNamesButTheFileIsLeftAlone() async throws {
        let url = folder.appending(path: "Guide.pdf")
        try WelcomeGuide.data().write(to: url)
        let (model, _) = await MarkupFixture.open(url)
        let document = try #require(model.document)
        let key = PDFAnnotationKey(rawValue: "/TU")
        func names(_ document: PDFDocument) -> [String] {
            FormFields.widgets(in: document).map { (($0.value(forAnnotationKey: key) as? String) ?? "").replacingOccurrences(of: "\u{2060}", with: "") }
        }
        #expect(names(document) == ["Full name", "City", "I have tried the form"])
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: 80, y: 300, width: 150, height: 60))
        #expect(names(try #require(PDFDocument(url: url))) == ["", "", ""], "not written")
        #expect(names(document) == ["Full name", "City", "I have tried the form"], "still there after saving")
        #expect(FormFields.spokenName("topmostSubform[0].Page1[0].First_Name[0]") == "First Name")
        #expect(FormFields.spokenName("") == nil)
    }
}
