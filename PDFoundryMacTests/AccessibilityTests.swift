import AppKit
import PDFKit
import Testing
@testable import PDFoundry

/// What VoiceOver hears from the document window: toolbar items, the markup overlay, the drawing area and the
/// sidebar. Everything here runs off screen, in windows that are closed at the end.
@MainActor
struct AccessibilityTests {
    private let folder: URL
    private static let pdfType = "com.adobe.pdf"

    init() throws {
        folder = try MarkupFixture.folder("AccessibilityTests")
    }

    private func open(pages: [String] = ["First page", "Second page"]) throws -> PDFoundryDocument {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(pages), named: "Notes.pdf", in: folder)
        return try PDFoundryDocument(contentsOf: url, ofType: Self.pdfType)
    }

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

    // MARK: Toolbar

    @Test func everyToolbarItemHasALabelAndAToolTip() throws {
        let document = try open()
        let controller = DocumentWindowController(document: document)
        defer { controller.close(); document.close() }
        let toolbar = try #require(controller.window?.toolbar)
        let delegate = try #require(toolbar.delegate)
        let expected = ["Sidebar", "Markup", "Fill & Sign", "Pages", "Undo", "Redo", "Find", "Share", "Info"]
        var seen: [String] = []
        for identifier in ReaderToolbar.itemIdentifiers {
            let item = try #require(delegate.toolbar?(toolbar, itemForItemIdentifier: identifier, willBeInsertedIntoToolbar: true))
            seen.append(item.label)
            #expect(item.paletteLabel == item.label, "\(identifier.rawValue)")
            #expect(!(item.toolTip ?? "").isEmpty, "\(identifier.rawValue) has a tool tip")
            // An icon-only item is read out by its image's description or its button's label.
            if let button = item.view as? NSButton {
                #expect(button.accessibilityLabel() == item.label, "\(identifier.rawValue) button")
                #expect(button.image?.accessibilityDescription == item.label, "\(identifier.rawValue) image")
            } else if let image = item.image {
                // Share's image is the system's own ("share").
                #expect(image.accessibilityDescription?.lowercased() == item.label.lowercased(), "\(identifier.rawValue) image")
            }
        }
        #expect(seen == expected)
    }

    // MARK: Markup overlay

    @Test func overlayIsSilentWithNothingSelected() throws {
        let document = try open()
        let (canvas, model, window) = try canvas(for: document)
        defer { window.close(); document.close() }
        #expect(MarkupOverlayView.accessibilityText(for: model) == nil)
        #expect(!canvas.overlay.isAccessibilityElement())
    }

    @Test func selectedMarkAnnouncesItsKind() throws {
        let document = try open()
        let (canvas, model, window) = try canvas(for: document)
        defer { window.close(); document.close() }
        let page = try #require(model.document?.page(at: 0))
        let square = PDFAnnotation(bounds: CGRect(x: 100, y: 400, width: 80, height: 40), forType: .square, withProperties: nil)
        Annotations.tag(square)
        page.addAnnotation(square)
        model.selectedAnnotation = AnnotationSelection(annotation: square, page: page)

        let overlay = canvas.overlay
        #expect(overlay.isAccessibilityElement())
        #expect(overlay.accessibilityRole() == .layoutItem)
        #expect(overlay.accessibilityLabel() == "Selected Rectangle")
        #expect(overlay.accessibilityHelp()?.contains("arrow keys") == true)

        // VoiceOver's Delete action removes it, as the Delete key does.
        #expect(overlay.accessibilityPerformDelete())
        #expect(!page.annotations.contains(square))
        #expect(overlay.accessibilityLabel() == nil)
    }

    @Test(arguments: [("Highlight", "Selected Highlight"), ("Underline", "Selected Underline"),
                      ("StrikeOut", "Selected Strikethrough"), ("Text", "Selected Comment")])
    func textMarksAnnounceTheirKind(type: String, spoken: String) throws {
        let document = try open()
        let (_, model, window) = try canvas(for: document)
        defer { window.close(); document.close() }
        let page = try #require(model.document?.page(at: 0))
        let mark = PDFAnnotation(bounds: CGRect(x: 100, y: 400, width: 80, height: 20),
                                 forType: PDFAnnotationSubtype(rawValue: type), withProperties: nil)
        page.addAnnotation(mark)
        model.selectedAnnotation = AnnotationSelection(annotation: mark, page: page)
        #expect(MarkupOverlayView.accessibilityText(for: model) == spoken)
    }

    @Test func itemBeingPlacedIsNamedAndPressPlacesIt() throws {
        let document = try open()
        let (canvas, model, window) = try canvas(for: document)
        defer { window.close(); document.close() }
        model.beginPlacing(text: "Approved")
        canvas.update()
        let overlay = canvas.overlay
        #expect(overlay.accessibilityLabel() == "Item to place")
        #expect(overlay.accessibilityHelp()?.contains("Return") == true)
        let page = try #require(model.document?.page(at: 0))
        let before = page.annotations.count + (model.document?.page(at: 1)?.annotations.count ?? 0)
        #expect(overlay.accessibilityPerformPress())
        #expect(model.mode == .reading)
        let after = page.annotations.count + (model.document?.page(at: 1)?.annotations.count ?? 0)
        #expect(after == before + 1)
    }

    // MARK: Drawing area

    @Test func drawingAreaNamesItselfAndSaysWhetherItIsEmpty() {
        let ink = InkView()
        #expect(ink.isAccessibilityElement())
        #expect(ink.accessibilityRole() == .layoutArea)
        #expect(ink.accessibilityLabel() == "Drawing area")
        #expect(ink.accessibilityValue() as? String == "Empty")
        ink.accessibilityName = "Signature pad"
        #expect(ink.accessibilityLabel() == "Signature pad")
    }

    // MARK: Sidebar

    @Test func sidebarRowsAreReadWithTheirPage() {
        #expect(ReaderSidebar.pageLabel(3) == "Page 3")
        let chapter = ReaderModel.OutlineEntry(label: "Terms", page: nil, pageIndex: 4, children: nil)
        #expect(ReaderSidebar.contentsLabel(chapter) == "Terms, page 5")
        let heading = ReaderModel.OutlineEntry(label: "Appendix", page: nil, pageIndex: nil, children: nil)
        #expect(ReaderSidebar.contentsLabel(heading) == "Appendix")
    }
}
