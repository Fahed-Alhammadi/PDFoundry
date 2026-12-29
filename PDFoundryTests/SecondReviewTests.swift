import PDFKit
import SwiftUI
import Testing
import UIKit
@testable import PDFoundry

/// Fixes from the second review: wrapped text, marks on pages that don't start at 0,0, Save a Copy, buttons that go to a
/// page, and the Pages sheet.
@MainActor
struct SecondReviewTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("SecondReviewTests")
    }

    private func open(_ pages: [String] = [""], size: CGSize = CGSize(width: 612, height: 792), named name: String = "Doc") async throws -> (ReaderModel, PDFView, URL) {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(pages, size: size), named: name + ".pdf", in: folder)
        let (model, view) = await MarkupFixture.open(url)
        model.recovery = nil
        return (model, view, url)
    }

    private func makeStore() throws -> DocumentStore {
        let library = folder.appending(path: "Library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        return DocumentStore(directory: library, linksFile: folder.appending(path: "opened.json"), copyRoots: [], pinsFile: folder.appending(path: "pins.json"))
    }

    private func sign(_ model: ReaderModel, y: CGFloat = 200) {
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: 80, y: y, width: 150, height: 60))
    }

    // MARK: Wrapped text

    /// How many lines of ink the page has, and how wide they are in points.
    private func inkLines(_ page: PDFPage) throws -> (count: Int, width: CGFloat) {
        let image = try #require(PageImage.image(of: page, dpi: 288))
        let pixels = MarkupFixture.rgba(image)
        var lines = 0, wasInk = false, left = image.width, right = 0
        for y in 0..<image.height {
            var isInk = false
            for x in 0..<image.width where pixels[(y * image.width + x) * 4] < 128 {
                isInk = true
                left = min(left, x)
                right = max(right, x)
            }
            if isInk, !wasInk { lines += 1 }
            wasInk = isInk
        }
        return (lines, CGFloat(right - left) / 4)
    }

    /// Letters without gaps between a line's top and bottom, so each line is one band of ink.
    private static let long = String(repeating: "HELLO ", count: 20).trimmingCharacters(in: .whitespaces)

    @Test(arguments: [0.7, 0.4])
    func wrappedTextMadeSmallerKeepsTheLinesOfThePreview(factor: CGFloat) async throws {
        let (model, _, url) = try await open()
        model.beginPlacing(text: Self.long)
        model.layPlacement(in: CGSize(width: 390, height: 800))
        guard case .text(let preview) = model.placement?.content else { return }
        #expect(abs(preview.size.height - (2 * 12 * 1.2 + 4)) < 0.1, "two lines at 12 pt")
        model.nudgePlacement(factor: factor, in: CGSize(width: 390, height: 800))
        model.commitPlacement()

        for page in [try #require(model.document?.page(at: 0)), try #require(PDFDocument(url: url)?.page(at: 0))] {
            let mark = try #require(page.annotations.first)
            #expect(abs(mark.bounds.width - preview.size.width * factor) < 1)
            #expect(abs((TypedText(mark)?.size ?? 0) - 12 * factor) < 0.11)
            let ink = try inkLines(page)
            #expect(ink.count == 2, "\(ink)")
            #expect(ink.width > mark.bounds.width * 0.9, "it fills its box: \(ink) in \(mark.bounds)")
        }
    }

    @Test func aLineMadeAsWideAsThePageStaysOneLine() async throws {
        let (model, view, _) = try await open()
        let page = try #require(model.document?.page(at: 0))
        model.beginPlacing(text: "HELLO HELLO HELLO")
        let aspect = try #require(model.placement?.aspect)
        let shown = view.convert(page.bounds(for: .cropBox), from: page)
        model.placement?.rect = CGRect(x: shown.minX, y: shown.midY, width: shown.width, height: shown.width / aspect)
        model.commitPlacement()
        let ink = try inkLines(page)
        #expect(ink.count == 1 && ink.width > 580, "\(ink)")
    }

    // MARK: Pages that don't start at 0,0

    private func shifted() throws -> URL {
        try MarkupFixture.write(RawPDF.build([
            1: RawPDF.object("<< /Type /Catalog /Pages 2 0 R >>"),
            2: RawPDF.object("<< /Type /Pages /Kids [3 0 R] /Count 1 >>"),
            3: RawPDF.object("<< /Type /Page /Parent 2 0 R /MediaBox [40 60 652 852] /Contents 4 0 R >>"),
            4: RawPDF.stream("", Data("q Q".utf8)),
        ]), named: "Shifted.pdf", in: folder)
    }

    @Test func aMarkMadeJustNowIsUnderTheRedactionBoxOnAPageThatStartsElsewhere() async throws {
        let (model, _) = await MarkupFixture.open(try shifted())
        let page = try #require(model.document?.page(at: 0))
        let box = CGRect(x: 200, y: 300, width: 100, height: 40)
        model.beginPlacing(signature: MarkupFixture.signature)
        #expect(PDFOperations.stamp(MarkupFixture.signature, on: page, bounds: box) != nil)
        model.cancelMode()
        let before = try #require(PageImage.image(of: page, dpi: 72))
        let centre = try #require(MarkupFixture.darkCentre(before))
        #expect(abs(centre.x - (250 - 40) / 612) < 0.01 && abs(centre.y - (1 - (320 - 60) / 792)) < 0.01, "\(centre)")

        // The mark is black, as the box is: with a box over all of it nothing else is dark.
        let document = try #require(model.document)
        let made = try await Redaction.replacements(in: document, password: nil, boxes: [0: [box.insetBy(dx: -2, dy: -2)]]) { _, _ in }
        let redacted = try #require(made.first?.1)
        let image = try #require(PageImage.image(of: redacted, dpi: 72))
        #expect(abs(MarkupFixture.darkCount(image) - 104 * 44) < 200, "\(MarkupFixture.darkCount(image))")
        #expect(page.annotations.allSatisfy { $0.shouldDisplay }, "the page itself is as it was")
    }

    // MARK: Save a Copy

    private func changedElsewhere() async throws -> (ReaderModel, URL) {
        let (model, _, url) = try await open(["Lease"], named: "Lease")
        try MarkupFixture.textPDF(["Changed elsewhere"]).write(to: url)
        sign(model)
        #expect(model.saveProblem == .changedElsewhere)
        return (model, url)
    }

    @Test func anEditMadeWhileACopyIsSavedIsInTheCopy() async throws {
        let store = try makeStore()
        for index in 0..<4 {
            await store.refresh()
            _ = try await store.save(try #require(PDFDocument(data: MarkupFixture.textPDF(["\(index)"]))), named: "Other \(index)")
        }
        let (model, _) = try await changedElsewhere()
        let copying = Task { try await model.saveCopy(in: store) }
        // As soon as the main thread is free, a finger can edit.
        for _ in 0..<3 { await Task.yield() }
        sign(model, y: 400)
        try await copying.value
        await model.saved()
        #expect(model.url.lastPathComponent == "Lease.pdf" && model.url.path.contains("Library"))
        #expect(PDFDocument(url: model.url)?.page(at: 0)?.annotations.count == 2)
        #expect(!model.hasUnsavedEdits)
    }

    @Test func revertAfterACopyOfAProtectedDocument() async throws {
        let store = try makeStore()
        let (model, _, url) = try await open(["Lease"], named: "Lease")
        #expect(model.protect(with: "pw"))
        try MarkupFixture.textPDF(["Changed elsewhere"]).write(to: url)
        sign(model)
        try await model.saveCopy(in: store)
        sign(model, y: 400)
        #expect(model.revertToOriginal())
        #expect(model.canEdit && model.document?.page(at: 0)?.annotations.count == 1)
    }

    @Test func theOriginalCanBeOpenedAfterSavingACopy() async throws {
        let store = try makeStore()
        let (model, url) = try await changedElsewhere()
        store.path = [url]
        store.attach(model)
        try await model.saveCopy(in: store)

        store.show(model.url)
        #expect(store.visit == 0 && store.path == [url], "the copy is already shown")
        store.show(url)
        #expect(store.visit == 1 && store.path == [url], "a new reader of the original")
        #expect(store.keptReader(for: url) == nil && model.openedURL == model.url)
        let other = ReaderModel(url: url)
        store.attach(other)
        await store.settleReaders()
        store.show(url)
        #expect(store.visit == 1, "it is shown now")
    }

    /// On the real screens: `path` doesn't change, and still another reader takes the old one's place.
    @Test func theScreenShowsTheOriginalAfterSavingACopy() async throws {
        let store = try makeStore()
        let (model, url) = try await changedElsewhere()
        store.attach(model)
        store.path = [url]
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: LibraryView().environment(store).environment(SignatureStore()))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func pageView(_ view: UIView) -> PDFView? { view as? PDFView ?? view.subviews.lazy.compactMap(pageView).first }
        func shows(_ words: String) async -> Bool {
            for _ in 0..<100 {
                if pageView(window)?.document?.string?.contains(words) == true { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }
        #expect(await shows("Lease"))
        try await model.saveCopy(in: store)
        store.show(url)
        #expect(await shows("Changed elsewhere"))
    }

    // MARK: Buttons that go to a page

    /// Three pages; page 1 has a button to page 3 and one to page 2.
    private static func buttons() -> Data {
        func page(_ content: Int, _ annots: String = "") -> Data {
            RawPDF.object("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents \(content) 0 R /Resources << /Font << /F1 9 0 R >> >> /Annots [\(annots)] >>")
        }
        func text(_ words: String) -> Data { RawPDF.stream("", Data("BT /F1 24 Tf 90 600 Td (\(words)) Tj ET".utf8)) }
        func button(_ name: String, to target: Int, y: Int) -> Data {
            RawPDF.object("<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 65536 /T (\(name)) /Rect [80 \(y) 200 \(y + 20)] /F 4 /P 3 0 R /A << /S /GoTo /D [\(target) 0 R /XYZ 0 700 0] >> >>")
        }
        return RawPDF.build([
            1: RawPDF.object("<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [20 0 R 21 0 R] >> >>"),
            2: RawPDF.object("<< /Type /Pages /Kids [3 0 R 5 0 R 7 0 R] /Count 3 >>"),
            3: page(4, "20 0 R 21 0 R"), 4: text("PAGE1WORD"),
            5: page(6), 6: text("PAGE2WORD"),
            7: page(8), 8: text("PAGE3WORD"),
            9: RawPDF.object("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"),
            20: button("last", to: 7, y: 500), 21: button("second", to: 5, y: 400),
        ])
    }

    /// Where each button leads, by the words on the page.
    private func targets(_ data: Data?) throws -> [String: String] {
        let document = try #require(data.flatMap(PDFDocument.init(data:)))
        var result: [String: String] = [:]
        for index in 0..<document.pageCount {
            for button in document.page(at: index)?.annotations ?? [] where button.type == "Widget" {
                let page = (button.action as? PDFActionGoTo)?.destination.page
                result[button.fieldName ?? "?"] = page?.string.map { String($0.prefix(5)) } ?? "nowhere"
            }
        }
        return result
    }

    @Test func buttonsLeadToTheirPageInACopy() throws {
        let source = try #require(PDFDocument(data: Self.buttons()))
        #expect(try targets(Self.buttons()) == ["last": "PAGE3", "second": "PAGE2"])
        #expect(try targets(PDFOperations.unencrypted(source).dataRepresentation()) == ["last": "PAGE3", "second": "PAGE2"])
        let merged = try PDFOperations.merge([("A", MarkupFixture.textPDF(["First"])), ("B", Self.buttons())])
        #expect(try targets(merged.dataRepresentation()) == ["last": "PAGE3", "second": "PAGE2"])
        #expect(try targets(PDFOperations.extract([0, 2], from: source).dataRepresentation()) == ["last": "PAGE3", "second": "nowhere"],
                "the button stays, without a page to go to")
    }

    @Test func buttonsFollowPageChangesAndUndo() async throws {
        let url = try MarkupFixture.write(Self.buttons(), named: "Buttons.pdf", in: folder)
        let (model, _) = await MarkupFixture.open(url)
        func saved() throws -> [String: String] { try targets(try Data(contentsOf: url)) }
        model.deletePages([1])
        #expect(try saved() == ["last": "PAGE3", "second": "nowhere"])
        model.undo()
        #expect(try saved() == ["last": "PAGE3", "second": "PAGE2"])
        model.redo()
        #expect(try saved() == ["last": "PAGE3", "second": "nowhere"])
        model.undo()
        model.movePage(from: 2, to: 0)
        #expect(try saved() == ["last": "PAGE3", "second": "PAGE2"])
    }

    // MARK: Pages

    @Test func protectedPagesToAddSayWhatHelps() throws {
        let plain = try #require(PDFDocument(data: MarkupFixture.textPDF(["Secret"])))
        let data = try #require(plain.dataRepresentation(options: PDFOperations.writeOptions(password: "pw")))
        #expect(throws: PDFoundryError.protectedSource("Lease")) { try PDFOperations.unprotected(data, name: "Lease") }
        let message = PDFoundryError.protectedSource("Lease").localizedDescription
        #expect(message.contains("added") && message.contains("Remove Password"))
    }

    @Test func theThumbnailsUseTheBytesOfTheSave() async throws {
        let (model, _, url) = try await open(["1", "2"])
        let atFirst = try Data(contentsOf: url)
        model.isOrganizing = true
        #expect(model.pageRenderer()?.data == atFirst, "nothing changed: the file itself")
        model.rotatePages([1], by: 90)
        #expect(model.pageRenderer()?.data == (try Data(contentsOf: url)))

        // Not saved: the thumbnails still show the change.
        try MarkupFixture.textPDF(["Changed elsewhere"]).write(to: url)
        model.rotatePages([0], by: 90)
        #expect(model.saveProblem == .changedElsewhere)
        model.rotatePages([0, 1], by: 90)
        let renderer = try #require(model.pageRenderer())
        let first = try #require(await renderer.thumbnail(at: 0)), second = try #require(await renderer.thumbnail(at: 1))
        #expect(first.size.height > first.size.width && second.size.height > second.size.width)
        #expect(PDFDocument(data: renderer.data)?.page(at: 0)?.rotation == 180)
    }

    @Test func selectedPagesAreDraggedTogether() async throws {
        let (model, _, _) = try await open(["1", "2", "3", "4", "5"])
        func order() -> String {
            (0..<5).map { (model.document?.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }.joined()
        }
        model.movePages([0, 2], dragged: 0, onto: 3)
        #expect(order() == "24135", "dragged down: behind it")
        model.undo()
        model.movePages([2, 4], dragged: 4, onto: 1)
        #expect(order() == "13524", "dragged up: before it")
        model.undo()
        model.movePages([1, 3], dragged: 1, onto: 3)
        #expect(order() == "12345", "onto one of them: nothing moves")
    }

    // MARK: Highlights of older versions

    @Test func anOlderHighlightOverSeveralLinesIsDeletedAsOne() async throws {
        let (_, _, url) = try await open()
        let document = try #require(PDFDocument(url: url)), page = try #require(document.page(at: 0))
        func line(_ y: CGFloat, _ color: UIColor = .systemYellow) -> PDFAnnotation {
            let mark = PDFAnnotation(bounds: CGRect(x: 90, y: y, width: 200, height: 20), forType: .highlight, withProperties: nil)
            mark.color = color
            page.addAnnotation(mark)
            return mark
        }
        let made = Date(timeIntervalSince1970: 1_800_000_000)
        for y in [600, 570, 540] as [CGFloat] {
            let mark = line(y)
            Annotations.tag(mark)
            mark.modificationDate = made
        }
        let later = line(400), otherColor = line(300, .systemRed), foreign = line(200)
        for mark in [later, otherColor] { Annotations.tag(mark) }
        later.modificationDate = made.addingTimeInterval(20)
        otherColor.modificationDate = made
        foreign.modificationDate = made
        #expect(document.write(to: url))

        let (model, view) = await MarkupFixture.open(url)
        let opened = try #require(model.document?.page(at: 0))
        func tap(_ y: CGFloat) { model.select(at: view.convert(CGPoint(x: 150, y: y), from: opened)) }
        tap(580)
        let selected = try #require(model.selectedAnnotation)
        #expect(selected.others.count == 2 && abs(selected.bounds.height - 80) < 0.1, "all of it is outlined")
        model.deleteSelectedAnnotation()
        func saved() -> [CGFloat] { (PDFDocument(url: url)?.page(at: 0)?.annotations ?? []).map { $0.bounds.minY.rounded() }.sorted() }
        #expect(saved() == [200, 300, 400])
        model.undo()
        #expect(saved() == [200, 300, 400, 540, 570, 600], "one Undo step")
        tap(410)
        #expect(model.selectedAnnotation?.others.isEmpty == true)
        tap(210)
        #expect(model.selectedAnnotation?.others.isEmpty == true, "marks of other apps are left alone")
    }

    // MARK: Merge

    @Test func mergingTellsWhichFileAndLeavesNoCopies() async throws {
        let store = try makeStore()
        for name in ["A", "B", "C"] {
            _ = try await store.save(try #require(PDFDocument(data: MarkupFixture.textPDF([name]))), named: name)
        }
        var told: [Int] = []
        let url = try await store.merge(store.sorted(.name, matching: ""), named: "All", deleteOriginals: true) { done, total in
            told.append(done)
            #expect(total == 3)
        }
        #expect(told == [0, 1, 2])
        let merged = try #require(PDFDocument(url: url))
        #expect((0..<3).map { (merged.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) } == ["A", "B", "C"])
        let left = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
        #expect(!left.contains { $0.hasPrefix("New-") })
    }
}
