import AppKit
import PDFKit
import Testing
@testable import PDFoundry

/// The Mac's page organizer: selection with the Mac's clicks, page changes as one Undo step each, crop on the
/// selected pages, and Extract into a new untitled document.
@MainActor
@Suite(.serialized)
struct OrganizerTests {
    private let folder: URL
    private static let pdfType = "com.adobe.pdf"

    init() throws {
        folder = try MarkupFixture.folder("OrganizerTests")
    }

    // MARK: Helpers

    private func open(pages: [String] = ["Alpha", "Bravo", "Charlie"], name: String = "Pages.pdf") throws -> PDFoundryDocument {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(pages), named: name, in: folder)
        return try PDFoundryDocument(contentsOf: url, ofType: Self.pdfType)
    }

    /// The text of each page, in order (blank pages give "").
    private func texts(_ model: ReaderModel) -> [String] {
        guard let document = model.document else { return [] }
        return (0..<document.pageCount).map {
            document.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }

    private func rotations(_ model: ReaderModel) -> [Int] {
        guard let document = model.document else { return [] }
        return (0..<document.pageCount).compactMap { document.page(at: $0)?.rotation }
    }

    // MARK: Selection

    @Test func clicksSelectTheMacWay() throws {
        let document = try open(pages: ["A", "B", "C", "D", "E"])
        defer { document.close() }
        let state = OrganizerState(model: try #require(document.model))
        state.click(1)
        #expect(state.selectedIndexes == [1])
        state.click(3, command: true)
        #expect(state.selectedIndexes == [1, 3], "⌘-click adds")
        state.click(1, command: true)
        #expect(state.selectedIndexes == [3], "⌘-click on a selected page takes it out")
        state.click(0, shift: true)
        #expect(state.selectedIndexes == [0, 1, 3], "⇧-click adds the range from the last click (page 2)")
        state.click(4)
        state.click(2, shift: true)
        #expect(state.selectedIndexes == [2, 3, 4])
        state.click(2)
        #expect(state.selectedIndexes == [2], "a plain click selects only that page")
        state.selectAll()
        #expect(state.selectedIndexes == [0, 1, 2, 3, 4])
        state.deselectAll()
        #expect(state.selectedIndexes.isEmpty)
    }

    // MARK: Page changes

    @Test func rotateSelectionRotatesOnlySelected() throws {
        let document = try open()
        defer { document.close() }
        let model = try #require(document.model)
        let state = OrganizerState(model: model)
        state.click(0)
        state.click(2, command: true)
        state.rotate(by: 90)
        #expect(rotations(model) == [90, 0, 90])
        state.rotate(by: -90)
        state.rotate(by: -90)
        #expect(rotations(model) == [270, 0, 270])
        #expect(document.isDocumentEdited)
        #expect(state.selectedIndexes == [0, 2], "the selection stays")

        model.undo()
        #expect(rotations(model) == [0, 0, 0], "each rotation is one Undo step")
        model.undo()
        model.undo()
        #expect(rotations(model) == [0, 0, 0])
        #expect(!model.canUndo)
        model.redo()
        #expect(rotations(model) == [90, 0, 90])
    }

    @Test func deleteAllPagesIsRefused() throws {
        let document = try open()
        defer { document.close() }
        let model = try #require(document.model)
        let state = OrganizerState(model: model)
        state.selectAll()
        #expect(!state.canDelete)
        #expect(!state.delete())
        #expect(!model.deletePages([0, 1, 2]))
        #expect(texts(model) == ["Alpha", "Bravo", "Charlie"])
        #expect(!model.canUndo)

        state.click(0)
        state.click(2, command: true)
        #expect(state.canDelete)
        #expect(state.delete())
        #expect(texts(model) == ["Bravo"])
        #expect(model.pageCount == 1)
        #expect(state.selectedIndexes.isEmpty)
        state.selectAll()
        #expect(!state.delete(), "the last page can't be deleted")
        #expect(model.pageCount == 1)

        model.undo()
        #expect(texts(model) == ["Alpha", "Bravo", "Charlie"], "Undo puts the pages back where they were")
        #expect(model.pageCount == 3)
    }

    @Test func deletedPageComesBackWithItsMarks() throws {
        let document = try open()
        defer { document.close() }
        let model = try #require(document.model)
        let page = try #require(model.document?.page(at: 1))
        let mark = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 50, height: 50), forType: .square, withProperties: nil)
        Annotations.tag(mark)
        page.addAnnotation(mark)
        #expect(model.deletePages([1]))
        #expect(texts(model) == ["Alpha", "Charlie"])
        model.undo()
        let back = try #require(model.document?.page(at: 1))
        #expect(back === page)
        #expect(back.annotations.contains { $0 === mark })
    }

    @Test func reorderIsOneUndoStep() throws {
        let document = try open()
        defer { document.close() }
        let model = try #require(document.model)
        model.movePages(from: IndexSet(integer: 2), to: 0)
        #expect(texts(model) == ["Charlie", "Alpha", "Bravo"])
        #expect(model.canUndo)
        #expect(document.isDocumentEdited)

        model.undo()
        #expect(texts(model) == ["Alpha", "Bravo", "Charlie"])
        #expect(!model.canUndo, "the whole reorder was one step")
        #expect(model.canRedo)
        model.redo()
        #expect(texts(model) == ["Charlie", "Alpha", "Bravo"])
    }

    @Test func draggingSelectedPagesMovesThemAll() throws {
        let document = try open(pages: ["A", "B", "C", "D", "E"])
        defer { document.close() }
        let model = try #require(document.model)
        let state = OrganizerState(model: model)
        state.click(0)
        state.click(1, command: true)
        // A and B dropped on D: they take D's place, after C.
        #expect(state.drop(dragged: 1, onto: 3))
        #expect(texts(model) == ["C", "D", "A", "B", "E"])
        #expect(state.selectedIndexes == [2, 3], "the moved pages stay selected")
        // E alone (not selected) dropped on C.
        #expect(state.drop(dragged: 4, onto: 0))
        #expect(texts(model) == ["E", "C", "D", "A", "B"])
        #expect(!state.drop(dragged: 2, onto: 2), "a page dropped on itself changes nothing")

        model.undo()
        model.undo()
        #expect(texts(model) == ["A", "B", "C", "D", "E"])
        #expect(!model.canUndo)
    }

    @Test func duplicateAndBlankPageAreUndoable() throws {
        let document = try open()
        defer { document.close() }
        let model = try #require(document.model)
        let state = OrganizerState(model: model)
        state.click(1)
        state.duplicate()
        #expect(texts(model) == ["Alpha", "Bravo", "Bravo", "Charlie"])
        let original = try #require(model.document?.page(at: 1))
        let copy = try #require(model.document?.page(at: 2))
        #expect(original !== copy)

        state.click(3)
        state.addBlankPage()
        #expect(texts(model) == ["Alpha", "Bravo", "Bravo", "Charlie", ""])
        let blank = try #require(model.document?.page(at: 4))
        #expect(blank.bounds(for: .mediaBox).size == CGSize(width: 612, height: 792), "the size of the page before it")

        model.undo()
        #expect(texts(model) == ["Alpha", "Bravo", "Bravo", "Charlie"])
        model.undo()
        #expect(texts(model) == ["Alpha", "Bravo", "Charlie"])
        #expect(!model.canUndo)
    }

    @Test func pageChangesKeepEarlierUndoSteps() throws {
        let document = try open()
        defer { document.close() }
        let model = try #require(document.model)
        let page = try #require(model.document?.page(at: 0))
        model.crop(pages: [0], toDisplay: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
        let cropped = page.bounds(for: .cropBox)
        model.movePages(from: IndexSet(integer: 0), to: 3)
        #expect(texts(model) == ["Bravo", "Charlie", "Alpha"])
        model.undo()
        model.undo()
        #expect(texts(model) == ["Alpha", "Bravo", "Charlie"])
        #expect(page.bounds(for: .cropBox) == page.bounds(for: .mediaBox), "the crop from before the reorder is undone too")
        #expect(cropped != page.bounds(for: .mediaBox))
    }

    @Test func pageChangesWaitForRedactionBoxes() throws {
        let document = try open()
        defer { document.close() }
        let model = try #require(document.model)
        model.addRedaction(CGRect(x: 80, y: 650, width: 100, height: 30), page: 1)
        #expect(!model.rotatePages([0], by: 90), "boxes are kept by page number: nothing moves under them")
        #expect(rotations(model) == [0, 0, 0])
    }

    // MARK: Crop

    @Test func cropAppliesToSelectedPages() throws {
        let document = try open()
        defer { document.close() }
        let model = try #require(document.model)
        let pdf = try #require(model.document)
        let state = OrganizerState(model: model)
        state.click(0)
        state.click(2, command: true)
        let full = try #require(pdf.page(at: 1)).bounds(for: .mediaBox)

        let targets = try CropView.pages(for: .selected, current: 0, selected: state.selectedIndexes, pageCount: 3, range: "").get()
        #expect(targets == [0, 2])
        model.crop(pages: targets, toDisplay: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        let boxes = (0..<3).compactMap { pdf.page(at: $0)?.bounds(for: .cropBox) }
        // The top-left quarter, in page space (y up).
        #expect(boxes[0] == CGRect(x: 0, y: 396, width: 306, height: 396))
        #expect(boxes[1] == full, "a page not selected keeps its size")
        #expect(boxes[2] == boxes[0])
        #expect(document.isDocumentEdited)

        model.undo()
        #expect((0..<3).allSatisfy { pdf.page(at: $0)?.bounds(for: .cropBox) == full }, "one Undo step")
    }

    @Test func cropScopes() throws {
        #expect(try CropView.pages(for: .thisPage, current: 4, selected: [1, 4], pageCount: 6, range: "").get() == [4])
        #expect(try CropView.pages(for: .allPages, current: 0, selected: [], pageCount: 3, range: "").get() == [0, 1, 2])
        #expect(try CropView.pages(for: .range, current: 0, selected: [], pageCount: 6, range: "2-3, 6, 2").get() == [1, 2, 5])
        #expect(throws: (any Error).self) { try CropView.pages(for: .range, current: 0, selected: [], pageCount: 3, range: "9").get() }
    }

    // MARK: Extract

    @Test func extractOpensAnUntitledDocument() throws {
        let source = try open()
        defer { source.close() }
        let sourceURL = try #require(source.fileURL)
        let before = try Data(contentsOf: sourceURL)
        let model = try #require(source.model)
        let state = OrganizerState(model: model)
        state.click(0)
        state.click(2, command: true)

        let extracted = try #require(state.extract(name: "Pages (pages)", display: false))
        defer { extracted.close() }
        #expect(extracted.fileURL == nil, "untitled: ⌘S asks where to save it")
        #expect(extracted.displayName == "Pages (pages)")
        #expect(extracted.isDocumentEdited, "closing it asks to save")
        let pages = try #require(extracted.model?.document)
        #expect(pages.pageCount == 2)
        #expect(pages.page(at: 0)?.string?.contains("Alpha") == true)
        #expect(pages.page(at: 1)?.string?.contains("Charlie") == true)
        #expect(texts(model) == ["Alpha", "Bravo", "Charlie"], "the source is not changed")
        #expect(!source.isDocumentEdited)
        #expect(try Data(contentsOf: sourceURL) == before, "the source file is never written")
        #expect(NSDocumentController.shared.documents.contains { $0 === extracted })
    }

    @Test func openUntitledMakesAnEditedDocument() throws {
        let pdf = try #require(PDFDocument(data: MarkupFixture.textPDF(["One", "Two"])))
        let document = try MacDocuments.openUntitled(pdf, name: "Merged", display: false)
        defer { document.close() }
        #expect(document.fileURL == nil)
        #expect(document.displayName == "Merged")
        #expect(document.isDocumentEdited)
        #expect(document.model?.pageCount == 2)
        #expect(document.model?.canEdit == true)
        let data = try document.data(ofType: Self.pdfType)
        #expect(PDFDocument(data: data)?.pageCount == 2)
    }

    // MARK: Opening

    @Test(arguments: [ReaderWindowState.LeaveAnswer.apply, .discard, .cancel])
    func organizerWaitsForTheRedactionQuestion(_ answer: ReaderWindowState.LeaveAnswer) throws {
        let document = try open()
        defer { document.close() }
        let model = try #require(document.model)
        let state = ReaderWindowState()
        state.model = model
        state.openOrganizer()
        #expect(state.showOrganizer, "no boxes: it opens at once")
        state.showOrganizer = false

        model.addRedaction(CGRect(x: 80, y: 650, width: 100, height: 30), page: 1)
        state.openOrganizer()
        #expect(model.leaveRequest == .organizePages)
        #expect(!state.showOrganizer, "not before the answer")
        state.answerLeave(answer)
        #expect(state.showOrganizer == (answer != .cancel))
        #expect(model.pendingRedactionCount == (answer == .cancel ? 1 : 0))
    }

    @Test func pagesToolbarItemFollowsEditing() throws {
        let document = try open()
        defer { document.close() }
        let controller = DocumentWindowController(document: document)
        defer { controller.close() }
        #expect(controller.toolbarItem(ReaderToolbar.pages)?.isEnabled == true)
        controller.organizePages(nil)
        #expect(controller.state.showOrganizer)
    }

    // MARK: Search after page changes

    /// The model in a real page view, with the window state around it, searched for "page" and showing page 3.
    private func searched() throws -> (PDFoundryDocument, ReaderWindowState, ReaderCanvasView, NSWindow) {
        let document = try open(pages: ["Alpha page", "Bravo page", "Charlie page"])
        let model = try #require(document.model)
        let canvas = ReaderCanvasView(model: model)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        canvas.layoutSubtreeIfNeeded()
        canvas.pdfView.layoutDocumentView()
        let state = ReaderWindowState()
        state.model = model
        state.search("page")
        #expect(state.searchResults.count == 3)
        state.go(toPage: 2)
        return (document, state, canvas, window)
    }

    private func resultsAreInTheDocument(_ state: ReaderWindowState) -> Bool {
        guard let document = state.model?.document else { return false }
        return state.searchResults.allSatisfy { result in
            result.pages.allSatisfy { document.index(for: $0) != NSNotFound }
        }
    }

    @Test func undoOfAPageStepFindsTheSearchAgain() throws {
        let (document, state, canvas, window) = try searched()
        defer { TestCanvas.release(window); document.close() }
        let model = try #require(state.model)
        let shown = try #require(canvas.pdfView.currentPage)
        let organizer = OrganizerState(model: model)
        organizer.click(1)
        organizer.duplicate()
        state.organizerClosed()
        #expect(state.searchResults.count == 4, "the copy is found too")

        state.undo()
        #expect(model.pageCount == 3)
        #expect(state.searchResults.count == 3)
        #expect(resultsAreInTheDocument(state), "no result points at the page Undo took away")
        #expect(canvas.pdfView.currentPage === shown, "the page view stays where it was")
        #expect(state.currentResult == nil)

        state.redo()
        #expect(state.searchResults.count == 4)
        #expect(resultsAreInTheDocument(state))
        #expect(canvas.pdfView.currentPage === shown)

        // Delete, then Undo and Redo of the delete.
        organizer.click(0)
        #expect(organizer.delete())
        state.organizerClosed()
        state.undo()
        state.redo()
        #expect(resultsAreInTheDocument(state))
        #expect(state.searchResults.count == 3)
    }

    @Test func closingTheOrganizerFindsTheSearchOnlyWhenPagesChanged() throws {
        let (document, state, canvas, window) = try searched()
        defer { TestCanvas.release(window); document.close() }
        let model = try #require(state.model)
        let shown = try #require(canvas.pdfView.currentPage)
        state.show(1)
        let results = state.searchResults

        state.openOrganizer()
        #expect(model.rotatePages([0], by: 90))
        state.showOrganizer = false
        state.organizerClosed()
        #expect(state.searchResults.count == 3)
        #expect(zip(state.searchResults, results).allSatisfy { $0 === $1 }, "a rotation keeps the search as it was")
        #expect(state.currentResult == 1)

        canvas.pdfView.go(to: shown)
        state.openOrganizer()
        model.movePages(from: IndexSet(integer: 0), to: 3)
        state.showOrganizer = false
        state.organizerClosed()
        #expect(resultsAreInTheDocument(state))
        #expect(state.searchResults.first.flatMap { $0.pages.first }.map { model.document?.index(for: $0) } == 0)
        #expect(canvas.pdfView.currentPage === shown, "the page shown stays")
    }

    @Test func undoOfAPageStepEndsDrawing() throws {
        let document = try open()
        defer { document.close() }
        let model = try #require(document.model)
        #expect(model.rotatePages([1], by: 90))
        model.mode = .drawing
        model.undo()
        #expect(model.mode == .reading)
        #expect(rotations(model) == [0, 0, 0])
    }
}

