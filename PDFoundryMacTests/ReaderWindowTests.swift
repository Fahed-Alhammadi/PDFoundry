import AppKit
import PDFKit
import PencilKit
import Testing
@testable import PDFoundry

/// The Mac's document window: its toolbar, the page canvas with its mouse and keyboard handling, the ink view, and
/// the document's handling of fields and duplicates. No UI is driven through the screen: events are made and handed
/// to the views, and points are worked out with `view.convert(_:from: page)` (the Mac's PDFView has y pointing up).
@MainActor
@Suite(.serialized)
struct ReaderWindowTests {
    private let folder: URL
    private static let pdfType = "com.adobe.pdf"

    init() throws {
        folder = try MarkupFixture.folder("ReaderWindowTests")
    }

    // MARK: Helpers

    private func file(_ name: String = "Contract.pdf", pages: [String] = ["First page", "Second page"]) throws -> URL {
        try MarkupFixture.write(MarkupFixture.textPDF(pages), named: name, in: folder)
    }

    private func open(_ url: URL) throws -> PDFoundryDocument {
        try PDFoundryDocument(contentsOf: url, ofType: Self.pdfType)
    }

    /// The canvas the window shows, on its own in a window of its own (not on screen), laid out.
    private func canvas(for document: PDFoundryDocument) throws -> (ReaderCanvasView, ReaderModel, NSWindow) {
        let model = try #require(document.model)
        let canvas = ReaderCanvasView(model: model)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        canvas.layoutSubtreeIfNeeded()
        canvas.pdfView.layoutDocumentView()
        return (canvas, model, window)
    }

    /// Adds a rectangle the reader made at `bounds` (page space) on `page`.
    private func square(_ bounds: CGRect, on page: PDFPage) -> PDFAnnotation {
        let annotation = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
        Annotations.tag(annotation)
        page.addAnnotation(annotation)
        return annotation
    }

    /// The centre of `annotation` in the canvas.
    private func centre(of annotation: PDFAnnotation, on page: PDFPage, in canvas: ReaderCanvasView) -> CGPoint {
        let rect = canvas.convert(canvas.pdfView.convert(annotation.bounds, from: page), from: canvas.pdfView)
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    private func key(_ code: UInt16, _ characters: String, shift: Bool = false, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, in view: NSView, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                           windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                           clickCount: clicks, pressure: 1)!
    }

    private static let rightArrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)

    // MARK: Window

    @Test func toolbarHasAllItems() throws {
        let document = try open(try file())
        let controller = DocumentWindowController(document: document)
        let toolbar = try #require(controller.window?.toolbar)
        let delegate = try #require(toolbar.delegate)
        let expected = ["sidebar", "markup", "fillSign", "pages", "undo", "redo", "find", "share", "info"]
        #expect(ReaderToolbar.itemIdentifiers.map(\.rawValue) == expected)
        let shown = delegate.toolbarDefaultItemIdentifiers?(toolbar).map(\.rawValue).filter { expected.contains($0) }
        #expect(shown == expected, "in that order")
        #expect(toolbar.allowsUserCustomization)
        for identifier in ReaderToolbar.itemIdentifiers {
            #expect(delegate.toolbar?(toolbar, itemForItemIdentifier: identifier, willBeInsertedIntoToolbar: true) != nil,
                    "\(identifier.rawValue) has an item")
        }
        controller.close()
        document.close()
    }

    @Test func windowTitleIsFileName() throws {
        let document = try open(try file("Lease Agreement.pdf"))
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        let window = try #require(controller.window)
        #expect(window.title == document.displayName)
        #expect(window.title.hasPrefix("Lease Agreement"))
        #expect(window.tabbingMode == .automatic, "follows the system setting")
        #expect(controller.windowFrameAutosaveName.isEmpty == false, "the frame is kept per document")
        document.close()
    }

    @Test func readOnlyDocumentTurnsEditingOff() throws {
        let plain = try #require(PDFDocument(data: MarkupFixture.textPDF(["Locked down"])))
        let url = folder.appending(path: "Restricted.pdf")
        #expect(plain.write(to: url, withOptions: [
            .ownerPasswordOption: "owner", .userPasswordOption: "", .accessPermissionsOption: NSNumber(value: 0),
        ]))
        let document = try open(url)
        let controller = DocumentWindowController(document: document)
        controller.refreshToolbar()
        #expect(document.isReadOnlyPDF)
        #expect(controller.state.isReadOnly)
        for identifier in [ReaderToolbar.markup, ReaderToolbar.fillSign, ReaderToolbar.pages] {
            #expect(controller.toolbarItem(identifier)?.isEnabled == false, "\(identifier.rawValue) is off")
        }
        controller.close()
        document.close()
    }

    // MARK: Keyboard

    @Test func arrowNudgeMovesSelection() throws {
        let document = try open(try file())
        let (canvas, model, window) = try canvas(for: document)
        defer { window.close(); document.close() }
        let page = try #require(model.document?.page(at: 0))
        let mark = square(CGRect(x: 100, y: 400, width: 80, height: 40), on: page)
        model.selectedAnnotation = AnnotationSelection(annotation: mark, page: page)

        model.nudge(dx: 1, dy: 0)
        #expect(mark.bounds.minX == 101 && mark.bounds.minY == 400)
        // The keyboard: → moves 1 pt, ⇧→ 10 pt.
        canvas.overlay.keyDown(with: key(124, Self.rightArrow, in: window))
        #expect(mark.bounds.minX == 102)
        canvas.overlay.keyDown(with: key(124, Self.rightArrow, shift: true, in: window))
        #expect(mark.bounds.minX == 112)
        // ↑ moves up on the screen: up the page.
        canvas.overlay.keyDown(with: key(126, String(UnicodeScalar(NSUpArrowFunctionKey)!), in: window))
        #expect(mark.bounds.minY == 401)
        #expect(mark.bounds.size == CGSize(width: 80, height: 40))

        // Each nudge is one Undo step.
        model.undo()
        #expect(mark.bounds.origin == CGPoint(x: 112, y: 400))
        model.undo()
        #expect(mark.bounds.minX == 102)
        model.undo()
        #expect(mark.bounds.minX == 101)
        model.undo()
        #expect(mark.bounds.minX == 100)
        #expect(document.isDocumentEdited)
    }

    @Test func deleteKeyRemovesSelectedMark() throws {
        let document = try open(try file())
        let (canvas, model, window) = try canvas(for: document)
        defer { window.close(); document.close() }
        let page = try #require(model.document?.page(at: 0))
        let mark = square(CGRect(x: 100, y: 400, width: 80, height: 40), on: page)

        // Nothing selected: Delete does nothing.
        canvas.overlay.keyDown(with: key(51, "\u{7F}", in: window))
        #expect(page.annotations.count == 1)

        model.selectedAnnotation = AnnotationSelection(annotation: mark, page: page)
        canvas.overlay.keyDown(with: key(51, "\u{7F}", in: window))
        #expect(page.annotations.isEmpty)
        #expect(model.selectedAnnotation == nil)
        model.undo()
        #expect(page.annotations.count == 1)

        // Forward Delete too.
        model.selectedAnnotation = AnnotationSelection(annotation: mark, page: page)
        canvas.overlay.keyDown(with: key(117, String(UnicodeScalar(NSDeleteFunctionKey)!), in: window))
        #expect(page.annotations.isEmpty)
    }

    // MARK: Mouse

    @Test func clickSelectsAMarkAndDragMovesIt() throws {
        let document = try open(try file())
        let (canvas, model, _) = try canvas(for: document)
        defer { document.close() }
        let page = try #require(model.document?.page(at: 0))
        let mark = square(CGRect(x: 100, y: 500, width: 120, height: 60), on: page)
        let start = mark.bounds
        let point = centre(of: mark, on: page, in: canvas)

        // The overlay takes clicks on a mark; elsewhere the PDFView gets them (text selection, fields, links).
        #expect(canvas.overlay.hitTest(canvas.convert(point, to: canvas.overlay.superview)) === canvas.overlay)
        #expect(canvas.overlay.hitTest(canvas.convert(CGPoint(x: 5, y: 5), to: canvas.overlay.superview)) == nil)

        canvas.overlay.mouseDown(with: mouse(.leftMouseDown, at: point, in: canvas))
        #expect(model.selectedAnnotation?.annotation === mark)
        // Dragged 30 right and 20 up on the screen.
        canvas.overlay.mouseDragged(with: mouse(.leftMouseDragged, at: CGPoint(x: point.x + 30, y: point.y + 20), in: canvas))
        canvas.overlay.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: point.x + 30, y: point.y + 20), in: canvas))
        let scale = canvas.pdfView.scaleFactor
        #expect(abs(mark.bounds.minX - (start.minX + 30 / scale)) < 0.5)
        #expect(abs(mark.bounds.minY - (start.minY + 20 / scale)) < 0.5, "up the page, not down")
        #expect(abs(mark.bounds.width - start.width) < 0.01 && abs(mark.bounds.height - start.height) < 0.01)

        model.undo()
        #expect(mark.bounds == start, "the drag is one Undo step")
    }

    @Test func cornerHandleResizesTheMark() throws {
        let document = try open(try file())
        let (canvas, model, _) = try canvas(for: document)
        defer { document.close() }
        let page = try #require(model.document?.page(at: 0))
        let mark = square(CGRect(x: 100, y: 500, width: 120, height: 60), on: page)
        model.selectedAnnotation = AnnotationSelection(annotation: mark, page: page)
        // The top-right corner (max x, max y on the Mac), dragged 20 right and 10 up.
        let frame = canvas.convert(canvas.pdfView.convert(mark.bounds, from: page), from: canvas.pdfView)
        let corner = CGPoint(x: frame.maxX, y: frame.maxY)
        canvas.overlay.mouseDown(with: mouse(.leftMouseDown, at: corner, in: canvas))
        canvas.overlay.mouseDragged(with: mouse(.leftMouseDragged, at: CGPoint(x: corner.x + 20, y: corner.y + 10), in: canvas))
        canvas.overlay.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: corner.x + 20, y: corner.y + 10), in: canvas))
        let scale = canvas.pdfView.scaleFactor
        #expect(abs(mark.bounds.minX - 100) < 0.5 && abs(mark.bounds.minY - 500) < 0.5, "the opposite corner stays")
        #expect(abs(mark.bounds.width - (120 + 20 / scale)) < 0.5)
        #expect(abs(mark.bounds.height - (60 + 10 / scale)) < 0.5)
    }

    @Test func shapeDraggedWithTheMouseLandsWhereItWasDrawn() throws {
        let document = try open(try file())
        let (canvas, model, _) = try canvas(for: document)
        defer { document.close() }
        let page = try #require(model.document?.page(at: 0))
        model.toolMode = .markup
        model.beginShape(.rectangle, color: Mark.ink)
        let a = canvas.convert(canvas.pdfView.convert(CGPoint(x: 100, y: 600), from: page), from: canvas.pdfView)
        let b = canvas.convert(canvas.pdfView.convert(CGPoint(x: 200, y: 650), from: page), from: canvas.pdfView)
        #expect(canvas.overlay.hitTest(canvas.convert(a, to: canvas.overlay.superview)) === canvas.overlay)
        canvas.overlay.mouseDown(with: mouse(.leftMouseDown, at: a, in: canvas))
        canvas.overlay.mouseDragged(with: mouse(.leftMouseDragged, at: b, in: canvas))
        #expect(model.boxDraft != nil)
        canvas.overlay.mouseUp(with: mouse(.leftMouseUp, at: b, in: canvas))
        let shape = try #require(page.annotations.first)
        #expect(shape.type == "Square")
        #expect(abs(shape.bounds.minX - 100) < 1 && abs(shape.bounds.minY - 600) < 1)
        #expect(abs(shape.bounds.maxX - 200) < 1 && abs(shape.bounds.maxY - 650) < 1)
        #expect(model.mode == .shaping, "the tool stays on for the next one")
    }

    // MARK: Page analysis

    @Test func pdfKitPageAnalysisIsOff() throws {
        let document = try open(try file())
        let (canvas, _, _) = try canvas(for: document)
        defer { document.close() }
        try #require(canvas.pdfView.responds(to: NSSelectorFromString("setDocumentAnalysisEnabled:")),
                     "PDFView no longer has the switch: check whether its page analysis can still starve GCD")
        #expect(canvas.pdfView.value(forKey: "documentAnalysisEnabled") as? Bool == false)
    }

    /// With PDFKit's own page analysis on, about 55 documents opened at once left every dispatch thread waiting for
    /// Vision for ever, and the next Draw hung the main thread. Now dispatch work still runs with 70 open.
    @Test func manyOpenDocumentsLeaveDispatchThreadsFree() throws {
        var open: [(PDFoundryDocument, NSWindow)] = []
        for index in 0..<70 {
            let document = try self.open(try file("Many \(index).pdf"))
            let (_, _, window) = try canvas(for: document)
            open.append((document, window))
        }
        defer {
            for (document, window) in open {
                window.close()
                document.close()
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let ran = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async { ran.signal() }
        #expect(ran.wait(timeout: .now() + 10) == .success, "a dispatch thread was free")
    }

    // MARK: Drawing

    @Test func drawnStrokeCommitsToThePageUnderIt() throws {
        let document = try open(try file(pages: ["", ""]))
        let (canvas, model, _) = try canvas(for: document)
        defer { document.close() }
        let first = try #require(model.document?.page(at: 0))
        let second = try #require(model.document?.page(at: 1))
        model.toolMode = .markup
        model.beginDrawing()
        canvas.update()
        #expect(!canvas.ink.isHidden)

        // A long stroke near the top of the first page, and a short one under it: the drawing is not symmetric,
        // so a flipped stamp would show the short stroke on top.
        func view(_ point: CGPoint) -> CGPoint {
            canvas.convert(canvas.pdfView.convert(point, from: first), from: canvas.pdfView)
        }
        let strokes: [[CGPoint]] = [
            [CGPoint(x: 100, y: 700), CGPoint(x: 200, y: 700), CGPoint(x: 300, y: 700)],
            [CGPoint(x: 100, y: 640), CGPoint(x: 120, y: 640)],
        ]
        for points in strokes {
            canvas.ink.mouseDown(with: mouse(.leftMouseDown, at: view(points[0]), in: canvas))
            for point in points.dropFirst() {
                canvas.ink.mouseDragged(with: mouse(.leftMouseDragged, at: view(point), in: canvas))
            }
            canvas.ink.mouseUp(with: mouse(.leftMouseUp, at: view(points.last!), in: canvas))
        }
        #expect(canvas.ink.drawing.strokes.count == 2)
        #expect(model.drawing.strokes.count == 2, "the model has the strokes")
        model.commitDrawing()

        #expect(second.annotations.isEmpty, "not on another page")
        let stamp = try #require(first.annotations.first)
        #expect(stamp.bounds.minX < 100 && stamp.bounds.maxX > 300)
        #expect(stamp.bounds.minY < 640 && stamp.bounds.maxY > 700, "where it was drawn")
        #expect(stamp.bounds.maxY < 720)

        // Upright: the long stroke is at the top of the stamp.
        let image = try #require(PageImage.image(of: first, dpi: 72))
        let pixels = MarkupFixture.rgba(image)
        func darkInRow(pageY: CGFloat) -> Int {
            let row = Int((first.bounds(for: .cropBox).maxY - pageY).rounded())
            return (0..<image.width).filter { x in
                let o = (row * image.width + x) * 4
                return pixels[o] < 100 && pixels[o + 1] < 100 && pixels[o + 2] < 100
            }.count
        }
        #expect(darkInRow(pageY: 700) > 150, "the long stroke at the top")
        #expect((10..<60).contains(darkInRow(pageY: 640)), "the short stroke below it")

        canvas.ink.clear()
        #expect(canvas.ink.drawing.strokes.isEmpty)
    }

    // MARK: Sidebar

    @Test func sidebarReorderMovesPages() throws {
        let document = try open(try file(pages: ["Alpha", "Bravo", "Charlie"]))
        defer { document.close() }
        let model = try #require(document.model)
        model.movePages(from: IndexSet(integer: 2), to: 0)
        let texts = (0..<3).compactMap { model.document?.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
        #expect(texts == ["Charlie", "Alpha", "Bravo"])
        #expect(document.isDocumentEdited)
    }

    // MARK: Document

    @Test func dataTakesAFieldStillBeingEdited() throws {
        let url = folder.appending(path: "Form.pdf")
        try FormFixture.write(to: url)
        let document = try open(url)
        defer { document.close() }
        let model = try #require(document.model)
        let pdf = try #require(model.document)
        let name = try #require(FormFields.widgets(in: pdf).first { $0.fieldName == "name" })
        // Typed in the field; the editor hasn't closed yet, so nothing told the model.
        name.widgetStringValue = "Ada Lovelace"
        let data = try document.data(ofType: Self.pdfType)
        let saved = try #require(PDFDocument(data: data))
        let field = try #require(FormFields.widgets(in: saved).first { $0.fieldName == "name" })
        #expect(field.widgetStringValue == "Ada Lovelace")
        #expect(model.canUndo, "the typed value is an Undo step")
    }

    @Test func duplicateOfProtectedDocumentDoesNotAskAgain() throws {
        let plain = try #require(PDFDocument(data: MarkupFixture.textPDF(["Secret"])))
        let data = try #require(plain.dataRepresentation(options: PDFOperations.writeOptions(password: "pw")))
        let url = try MarkupFixture.write(data, named: "Secret.pdf", in: folder)
        let answers = ScriptedPasswords(["pw"])
        let real = PDFoundryDocument.passwordAsker
        PDFoundryDocument.passwordAsker = answers
        defer { PDFoundryDocument.passwordAsker = real }

        let document = try open(url)
        defer { document.close() }
        #expect(answers.asked.count == 1)
        let copy = try #require(try document.duplicate() as? PDFoundryDocument)
        defer { copy.close() }
        #expect(answers.asked.count == 1, "the copy is opened with the same password")
        #expect(copy.model?.canEdit == true)
        #expect(copy.model?.isProtected == true, "the copy stays protected")
    }
    // MARK: Review fixes

    /// A flipped view, as SwiftUI's hosting views are.
    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<150 where !condition() {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func clickThroughWorksInAFlippedOffsetHost() throws {
        let document = try open(try file())
        defer { document.close() }
        let model = try #require(document.model)
        let canvas = ReaderCanvasView(model: model)
        let host = FlippedView(frame: CGRect(x: 0, y: 0, width: 700, height: 1000))
        canvas.frame = CGRect(x: 40, y: 150, width: 600, height: 800)
        host.addSubview(canvas)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        canvas.layoutSubtreeIfNeeded()
        canvas.pdfView.layoutDocumentView()

        let page = try #require(model.document?.page(at: 0))
        let mark = square(CGRect(x: 100, y: 600, width: 120, height: 60), on: page)
        model.selectedAnnotation = AnnotationSelection(annotation: mark, page: page)
        let markPoint = centre(of: mark, on: page, in: canvas)
        // An empty spot whose point in the host's (flipped, offset) space is the mark's point in the canvas:
        // reading the point in the wrong space would land on the mark.
        let empty = canvas.convert(markPoint, from: host)
        try #require(canvas.bounds.contains(empty))
        try #require(canvas.overlay.hitTest(empty) == nil, "nothing of the overlay's at the empty spot")

        canvas.clickedThrough(atWindowPoint: canvas.convert(empty, to: nil))
        #expect(model.selectedAnnotation == nil, "a click away from the mark deselects it")

        // A click the overlay takes (on the mark) is not also handed to the model as a tap.
        model.selectedAnnotation = nil
        model.mode = .commenting
        canvas.clickedThrough(atWindowPoint: canvas.convert(markPoint, to: nil))
        #expect(model.commentDraft == nil, "the overlay's click is not handled twice")
        model.cancelMode()
    }

    @Test func contextMenuDoesNotKeepTheModel() async throws {
        weak var weakModel: ReaderModel?
        try autoreleasepool {
            let pdf = try #require(PDFDocument(data: MarkupFixture.textPDF(["Menu"])))
            let model = ReaderModel(document: pdf, url: folder.appending(path: "Menu.pdf"), password: nil, target: .host(onEdit: {}))
            weakModel = model
            let canvas = ReaderCanvasView(model: model)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.titled],
                                  backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            canvas.layoutSubtreeIfNeeded()
            canvas.pdfView.layoutDocumentView()
            let page = try #require(pdf.page(at: 0))
            let mark = square(CGRect(x: 100, y: 500, width: 120, height: 60), on: page)
            let menu = canvas.overlay.menu(for: mouse(.rightMouseDown, at: centre(of: mark, on: page, in: canvas), in: canvas))
            #expect(menu?.items.map(\.title) == ["Delete Rectangle"])
            window.contentView = nil
            window.close()
        }
        await waitUntil { weakModel == nil }
        #expect(weakModel == nil, "the menu and its actions don't keep the document's model alive")
    }

    @Test func reorderAfterSearchKeepsTheViewWorking() throws {
        let document = try open(try file(pages: ["Alpha page", "Bravo page", "Charlie page"]))
        let (canvas, model, window) = try canvas(for: document)
        defer { window.close(); document.close() }
        let state = ReaderWindowState()
        state.model = model
        state.search("page")
        #expect(state.searchResults.count == 3)
        #expect(canvas.pdfView.highlightedSelections?.count == 3)

        state.movePages(from: IndexSet(integer: 2), to: 0)
        canvas.layoutSubtreeIfNeeded()
        canvas.pdfView.layoutDocumentView()
        let texts = (0..<3).compactMap { model.document?.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
        #expect(texts == ["Charlie page", "Alpha page", "Bravo page"])
        #expect(canvas.pdfView.document === model.document, "the page view shows the document again")
        #expect(state.searchResults.count == 3, "the search is run again for the new order")
        let first = try #require(state.searchResults.first?.pages.first)
        #expect(model.document?.index(for: first) == 0)
    }

    @Test(arguments: [ReaderWindowState.LeaveAnswer.apply, .discard, .cancel])
    func sidebarReorderWaitsForTheRedactionQuestion(_ answer: ReaderWindowState.LeaveAnswer) throws {
        let document = try open(try file(pages: ["Alpha", "Bravo", "Charlie"]))
        let (_, model, window) = try canvas(for: document)
        defer { window.close(); document.close() }
        let state = ReaderWindowState()
        state.model = model
        func texts() -> [String] {
            (0..<3).compactMap { model.document?.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        model.addRedaction(CGRect(x: 80, y: 650, width: 100, height: 30), page: 1)
        state.movePages(from: IndexSet(integer: 2), to: 0)
        #expect(model.leaveRequest == .organizePages)
        #expect(texts() == ["Alpha", "Bravo", "Charlie"], "nothing moves before the answer")

        state.answerLeave(answer)
        #expect(model.leaveRequest == nil)
        if answer == .cancel {
            #expect(texts() == ["Alpha", "Bravo", "Charlie"])
            #expect(model.pendingRedactionCount == 1)
        } else {
            #expect(model.pendingRedactionCount == 0)
            // An applied page becomes an image without text, so only the order of the others is checked there.
            let order = texts()
            #expect(order.first == "Charlie", "the reorder carries on")
            if answer == .discard { #expect(order == ["Charlie", "Alpha", "Bravo"]) }
        }
    }

    @Test(arguments: [ReaderWindowState.LeaveAnswer.apply, .discard, .cancel])
    func closingWithRedactionBoxesAsksFirst(_ answer: ReaderWindowState.LeaveAnswer) async throws {
        let document = try open(try file())
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        defer { try? NSFileVersion.removeOtherVersionsOfItem(at: document.fileURL!); document.close() }
        document.versionWarning = ScriptedVersionWarning(true)
        let model = try #require(document.model)
        model.addRedaction(CGRect(x: 80, y: 650, width: 100, height: 30), page: 0)
        let recorder = CloseRecorder()

        document.canClose(withDelegate: recorder, shouldClose: #selector(CloseRecorder.document(_:shouldClose:contextInfo:)),
                          contextInfo: nil)
        #expect(model.leaveRequest == .leaveDocument, "the window asks Apply / Discard / Cancel")
        #expect(recorder.answers.isEmpty, "nothing is decided before the answer")

        controller.state.answerLeave(answer)
        await waitUntil { !recorder.answers.isEmpty }
        #expect(recorder.answers == [answer != .cancel])
        switch answer {
        case .apply:
            #expect(model.pendingRedactionCount == 0)
            #expect(model.canUndo, "the boxes were blacked out")
        case .discard:
            #expect(model.pendingRedactionCount == 0)
            #expect(!model.canUndo)
        case .cancel:
            #expect(model.pendingRedactionCount == 1, "the boxes stay")
        }
    }

    @Test func closingWithoutRedactionBoxesDoesNotAsk() async throws {
        let document = try open(try file())
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        defer { document.close() }
        let recorder = CloseRecorder()
        document.canClose(withDelegate: recorder, shouldClose: #selector(CloseRecorder.document(_:shouldClose:contextInfo:)),
                          contextInfo: nil)
        await waitUntil { !recorder.answers.isEmpty }
        #expect(recorder.answers == [true])
        #expect(document.model?.leaveRequest == nil)
    }

    @Test(arguments: [ReaderWindowState.LeaveAnswer.apply, .discard, .cancel])
    func revertWithRedactionBoxesAsksFirst(_ answer: ReaderWindowState.LeaveAnswer) async throws {
        let document = try open(try file())
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        defer { try? NSFileVersion.removeOtherVersionsOfItem(at: document.fileURL!); document.close() }
        document.versionWarning = ScriptedVersionWarning(true)
        let model = try #require(document.model)
        var reverts: [Bool] = []
        document.revertAfterQuestion = { browse, _ in reverts.append(browse) }

        // No boxes: Revert To goes straight on.
        document.browseVersions(nil)
        #expect(reverts == [true])

        model.addRedaction(CGRect(x: 80, y: 650, width: 100, height: 30), page: 0)
        document.revertToSaved(nil)
        #expect(model.leaveRequest == .revert)
        #expect(reverts == [true], "not reverted before the answer")
        controller.state.answerLeave(answer)
        // Apply saves the file first (and deletes its older versions), then the revert goes on.
        await waitUntil { reverts.count == 2 || answer == .cancel }
        if answer == .cancel {
            #expect(reverts == [true])
            #expect(model.pendingRedactionCount == 1)
        } else {
            #expect(reverts == [true, false])
            #expect(model.pendingRedactionCount == 0)
        }
    }
}

/// Stands in for NSDocumentController in `canClose`: records each answer.
final class CloseRecorder: NSObject {
    var answers: [Bool] = []
    @objc func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        answers.append(shouldClose)
    }
}
