import AppKit
import PDFKit
import PencilKit
import Testing
@testable import PDFoundry

/// Fill & Sign on the Mac: the signature pad (`InkView`), the signature sheet's model (images chosen from a file or
/// dropped on it), the Fill & Sign row's actions, and moving between form fields with Tab. Signatures go to
/// `SignatureStore`s in temporary folders, never the app's own Application Support.
@MainActor
@Suite(.serialized)
struct SignTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("SignTests")
    }

    // MARK: Helpers

    /// An ink view in a window of its own (not on screen).
    private func pad() -> (InkView, NSWindow) {
        let ink = InkView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let window = NSWindow(contentRect: ink.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = ink
        return (ink, window)
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, in view: NSView, pressure: Float = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                           windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                           clickCount: 1, pressure: pressure)!
    }

    /// Drags through `points` in `ink`.
    private func draw(_ points: [CGPoint], in ink: InkView, pressure: Float = 1) {
        ink.mouseDown(with: mouse(.leftMouseDown, at: points[0], in: ink, pressure: pressure))
        for point in points.dropFirst() {
            ink.mouseDragged(with: mouse(.leftMouseDragged, at: point, in: ink, pressure: pressure))
        }
        ink.mouseUp(with: mouse(.leftMouseUp, at: points.last!, in: ink, pressure: pressure))
    }

    /// A photo of a signature: light grey paper with a dark blue scribble across the middle.
    private func signaturePhoto(width: Int = 600, height: Int = 240, ink: Bool = true) -> Data {
        let format = TestImageRendererFormat()
        format.scale = 1
        let image = TestImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            PlatformColor(white: 0.93, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            guard ink else { return }
            PlatformColor(red: 0.05, green: 0.1, blue: 0.45, alpha: 1).setFill()
            context.fill(CGRect(x: 100, y: 100, width: 400, height: 12))
            context.fill(CGRect(x: 150, y: 60, width: 10, height: 120))
        }
        return image.pngBytes!
    }

    private func pngs(in store: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "png" }
    }

    /// The image's pixels, top row first, with their own alpha (not over white, as `MarkupFixture.rgba` draws them).
    private func rgba(_ image: NSImage) throws -> (pixels: [UInt8], width: Int, height: Int) {
        let cg = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let width = cg.width, height = cg.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return (data, width, height)
    }

    // MARK: Pad

    @Test func inkStrokesBecomeDrawing() {
        let (ink, window) = pad()
        defer { window.close() }
        var reported = 0
        ink.onChange = { _ in reported += 1 }
        draw([CGPoint(x: 40, y: 60), CGPoint(x: 120, y: 90), CGPoint(x: 220, y: 70)], in: ink)
        #expect(ink.drawing.strokes.count == 1)
        #expect(reported == 1)
        let bounds = ink.drawing.bounds
        #expect(bounds.minX < 45 && bounds.maxX > 215, "the stroke runs through the points")

        ink.clear()
        #expect(ink.drawing.strokes.isEmpty)
        #expect(ink.signatureImage() == nil, "nothing drawn, no image")
    }

    @Test func signatureImageIsTransparentAndTrimmed() throws {
        let (ink, window) = pad()
        defer { window.close() }
        // A stroke high up, going right and up: the image must show it the right way up.
        draw([CGPoint(x: 100, y: 120), CGPoint(x: 160, y: 130), CGPoint(x: 220, y: 160)], in: ink)
        let image = try #require(ink.signatureImage())
        let bounds = ink.drawing.bounds
        #expect(image.size.width <= bounds.width + 12.5 && image.size.height <= bounds.height + 12.5)
        #expect(image.size.width >= bounds.width && image.size.height >= bounds.height)

        let (pixels, width, height) = try rgba(image)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * width + x) * 4 + 3] }
        for (x, y) in [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)] {
            #expect(alpha(x, y) == 0, "corner (\(x), \(y)) is transparent")
        }
        // Upright: the stroke rises to the right, so on the image (rows top to bottom) the ink at the right edge
        // is near the top and the ink at the left edge is near the bottom.
        func inkRows(atColumn x: Int) -> [Int] { (0..<height).filter { alpha(x, $0) > 128 } }
        let left = inkRows(atColumn: width / 8), right = inkRows(atColumn: width * 7 / 8)
        let leftMean = left.reduce(0, +) / max(left.count, 1)
        let rightMean = right.reduce(0, +) / max(right.count, 1)
        #expect(!left.isEmpty && !right.isEmpty)
        #expect(rightMean < leftMean, "the right end of the stroke is higher up: the image is upright")
    }

    @Test func blueInkStaysBlueInTheImage() throws {
        let (ink, window) = pad()
        defer { window.close() }
        ink.color = SignaturePadInk.blue.color
        draw([CGPoint(x: 50, y: 50), CGPoint(x: 300, y: 60)], in: ink)
        let (pixels, width, height) = try rgba(try #require(ink.signatureImage()))
        var blue = 0
        for index in stride(from: 0, to: width * height * 4, by: 4) where pixels[index + 3] > 200 {
            if pixels[index + 2] > pixels[index] + 60 { blue += 1 }
        }
        #expect(blue > 50, "the ink is blue, also when rendered for the stamp")
    }

    @Test func pressureMakesTheLineThinnerWhenOn() {
        let (ink, window) = pad()
        defer { window.close() }
        ink.lineWidth = 4
        draw([CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 50)], in: ink, pressure: 0.2)
        #expect(ink.drawing.strokes[0].path.allSatisfy { $0.size.width == 4 }, "pressure is off by default")
        ink.clear()
        ink.usesPressure = true
        draw([CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 50)], in: ink, pressure: 0.2)
        let light = ink.drawing.strokes[0].path.map(\.size.width).max() ?? 0
        ink.clear()
        draw([CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 50)], in: ink, pressure: 1)
        let firm = ink.drawing.strokes[0].path.map(\.size.width).max() ?? 0
        #expect(light < firm)
        #expect(firm == 4, "a mouse (pressure 1) draws at the set width")
    }

    @Test func jitterIsSmoothed() {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 6), CGPoint(x: 20, y: -6), CGPoint(x: 30, y: 6), CGPoint(x: 40, y: 0)]
        let smoothed = InkView.smoothed(points)
        #expect(smoothed.count == points.count)
        #expect(smoothed.first == points.first && smoothed.last == points.last, "the ends stay where they were drawn")
        #expect(smoothed.dropFirst().dropLast().allSatisfy { abs($0.y) < 6 }, "the zigzag is flattened")
    }

    // MARK: Chosen image

    /// Counts calls of a read closure (which runs off the main thread).
    private nonisolated final class ReadCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        var value: Int { lock.withLock { calls } }
        func count() { lock.withLock { calls += 1 } }
    }

    private func sheetModel(_ kind: SignatureKind = .signature, purpose: SignatureSheetModel.Purpose = .use) -> (SignatureSheetModel, SignatureStore) {
        let store = SignatureStore(kind: kind, root: folder)
        return (SignatureSheetModel(store: store, purpose: purpose), store)
    }

    @Test func chosenImageGoesToStore() async throws {
        let (sheet, store) = sheetModel()
        #expect(sheet.screen == .pad, "nothing saved yet: the sheet opens on the pad")
        await sheet.open { [data = signaturePhoto()] in data }
        #expect(sheet.screen == .preview)
        #expect(sheet.removeBackground && sheet.keep, "both on by default")
        let image = try #require(sheet.result)
        // Background removed: the corners are clear.
        let (pixels, width, _) = try rgba(image)
        #expect(pixels[3] == 0 && pixels[(width - 1) * 4 + 3] == 0)

        let used = try #require(sheet.useImage())
        #expect(used === image)
        #expect(pngs(in: folder.appending(path: "Signatures")).count == 1)
        #expect(store.signatures.count == 1)
    }

    @Test func notKeepingDoesNotSave() async throws {
        let (sheet, store) = sheetModel()
        await sheet.open { [data = signaturePhoto()] in data }
        sheet.keep = false
        #expect(sheet.useImage() != nil)
        #expect(store.signatures.isEmpty)
    }

    @Test func initialsGoToTheirOwnStore() async throws {
        let (sheet, store) = sheetModel(.initials)
        await sheet.open { [data = signaturePhoto()] in data }
        _ = sheet.useImage()
        #expect(store.signatures.count == 1)
        #expect(pngs(in: folder.appending(path: "Initials")).count == 1)
        #expect(sheet.useTitle == "Use Initials")
    }

    @Test func settingsSavesWithoutTheSwitch() async throws {
        let (sheet, store) = sheetModel(purpose: .save)
        await sheet.open { [data = signaturePhoto()] in data }
        sheet.keep = false
        #expect(!sheet.showsKeepSwitch)
        #expect(sheet.useTitle == "Save Signature")
        _ = sheet.useImage()
        #expect(store.signatures.count == 1, "saving is the point in Settings")
    }

    @Test func padDrawsWithoutPressureLikeIOS() {
        let pad = SignaturePadState()
        #expect(!pad.ink.usesPressure && pad.ink.lineWidth == 4)
    }

    @Test func oversizedImageIsRefusedWithoutReadingIt() async throws {
        let (sheet, _) = sheetModel()
        // A good picture is showing.
        await sheet.open { [data = signaturePhoto()] in data }
        let shown = try #require(sheet.result)

        // A refused pick doesn't drop a good one still decoding.
        let pending = Task { await sheet.open { [data = signaturePhoto(width: 700)] in
            try? await Task.sleep(for: .milliseconds(200))
            return data
        } }
        try await Task.sleep(for: .milliseconds(20))
        await sheet.open(size: 50 * 1024 * 1024 + 1) { Data() }
        #expect(sheet.error == "This image is larger than 50 MB.")
        await pending.value
        let replaced = try #require(sheet.result)
        #expect(replaced !== shown, "the earlier good pick still arrived")
        let current = replaced

        // A dropped or chosen file over 50 MB: refused by its size, before it is read.
        let reads = ReadCounter()
        await sheet.open(size: 50 * 1024 * 1024 + 1) { reads.count(); return Data() }
        #expect(reads.value == 0)
        #expect(sheet.error == "This image is larger than 50 MB.")
        #expect(sheet.screen == .preview && sheet.result === current, "the sheet stays where it was")

        // A real file: its size comes from the file system (a sparse file, so nothing big is written).
        let big = folder.appending(path: "Big.png")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(60 * 1024 * 1024))
        try handle.close()
        sheet.error = nil
        await sheet.open(file: big)
        #expect(sheet.error == "This image is larger than 50 MB.")
        #expect(sheet.result === current)

        // Data whose size wasn't known beforehand is checked once read.
        sheet.error = nil
        await sheet.open { Data(count: 50 * 1024 * 1024 + 1) }
        #expect(sheet.error == "This image is larger than 50 MB.")
        #expect(sheet.screen == .preview && sheet.result === current)
        try? FileManager.default.removeItem(at: big)
    }

    @Test func aNewerPickWinsOverAnOlderOneStillDecoding() async throws {
        let (sheet, _) = sheetModel()
        let slow = signaturePhoto(width: 600, height: 240), fast = signaturePhoto(width: 800, height: 240)
        let older = Task {
            await sheet.open {
                try? await Task.sleep(for: .milliseconds(300))
                return slow
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        await sheet.open { fast }
        let newer = try #require(sheet.result).size
        await older.value
        #expect(sheet.result?.size == newer, "the older pick, finished last, did not replace the newer one")
        #expect(sheet.error == nil && !sheet.working)
    }

    @Test func unreadableImageShowsTheErrorAndStays() async {
        let (sheet, _) = sheetModel()
        await sheet.open { Data("not an image".utf8) }
        #expect(sheet.error == "This image could not be opened.")
        #expect(sheet.screen == .pad)
        await sheet.open { nil }
        #expect(sheet.error == "This image could not be opened.")
    }

    @Test func blankImageLeavesNothingUntilBackgroundIsKept() async throws {
        let (sheet, _) = sheetModel()
        await sheet.open { [data = signaturePhoto(ink: false)] in data }
        #expect(sheet.screen == .preview)
        #expect(sheet.result == nil)
        #expect(sheet.emptyMessage == "No signature found in this image. Turn off Remove Background to use it as is.")
        #expect(sheet.useImage() == nil, "Use is disabled")

        sheet.removeBackground = false
        await sheet.process()
        #expect(sheet.result != nil, "the original picture, as is")
        #expect(sheet.emptyMessage == nil)
    }

    @Test func drawnSignatureIsKeptWhenAsked() throws {
        let (sheet, store) = sheetModel()
        let (ink, window) = pad()
        defer { window.close() }
        draw([CGPoint(x: 40, y: 60), CGPoint(x: 220, y: 70)], in: ink)
        let image = try #require(ink.signatureImage())
        sheet.useDrawing(image)
        #expect(store.signatures.count == 1)
        sheet.keep = false
        sheet.useDrawing(image)
        #expect(store.signatures.count == 1)
    }

    @Test func sheetOpensOnTheListOnceSomethingIsSaved() throws {
        let (_, store) = sheetModel()
        let (ink, window) = pad()
        defer { window.close() }
        draw([CGPoint(x: 40, y: 60), CGPoint(x: 220, y: 70)], in: ink)
        store.add(try #require(ink.signatureImage()))
        let sheet = SignatureSheetModel(store: store, purpose: .use)
        #expect(sheet.screen == .list)
    }

    // MARK: Fill & Sign row

    @Test func dateTextUsesMediumStyle() {
        let date = Date(timeIntervalSince1970: 1_797_000_000)
        let locale = Locale(identifier: "en_US")
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.locale = locale
        style.timeZone = .current
        #expect(ReaderModel.todayText(date, locale: locale) == date.formatted(style))
    }

    private func window(for name: String = "Contract.pdf") throws -> (DocumentWindowController, PDFoundryDocument, ReaderWindowState, ReaderModel) {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["Sign here"]), named: name, in: folder)
        let document = try PDFoundryDocument(contentsOf: url, ofType: "com.adobe.pdf")
        let controller = DocumentWindowController(document: document)
        let state = controller.state
        return (controller, document, state, try #require(state.model))
    }

    @Test func fillSignToolbarItemIsOnForEditableDocuments() throws {
        let (controller, document, _, model) = try window()
        defer { controller.close(); document.close() }
        let item = try #require(controller.toolbarItem(ReaderToolbar.fillSign))
        #expect(item.isEnabled)
        controller.toggleFillSign(nil)
        #expect(model.toolMode == .fillSign)
        controller.toggleFillSign(nil)
        #expect(model.toolMode == .none)
    }

    @Test func fillSignRowActions() throws {
        let (controller, document, state, model) = try window()
        defer { controller.close(); document.close() }
        model.toolMode = .fillSign

        state.fillSign(.signature)
        #expect(state.signatureRequest == .signature)
        state.signatureRequest = nil
        state.fillSign(.initials)
        #expect(state.signatureRequest == .initials)
        state.signatureRequest = nil

        state.fillSign(.text)
        #expect(state.textPrompt == "" && state.textPromptTitle == "Add Text")
        state.textPrompt = nil
        state.fillSign(.date)
        #expect(state.textPrompt == ReaderModel.todayText() && state.textPromptTitle == "Add Date",
                "today's date, which can be changed before it is placed")
        state.textPrompt = nil

        state.fillSign(.mark(.check))
        #expect(model.mode == .placing)
        model.cancelMode()
        state.fillSign(.mark(.cross))
        #expect(model.mode == .placing)
        model.cancelMode()
        #expect(SignTests.rowItems == ["Signature", "Initials", "Text", "Date", "Check", "Cross"])
    }

    static let rowItems = FillSignRow.items.map(\.title)

    @Test func signatureFieldClickAsksForASignatureAndSignsIt() throws {
        let url = folder.appending(path: "Form.pdf")
        try FormFixture.write(to: url)
        let document = try PDFoundryDocument(contentsOf: url, ofType: "com.adobe.pdf")
        defer { document.close() }
        let model = try #require(document.model)
        let canvas = ReaderCanvasView(model: model)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { TestCanvas.release(window) }
        window.contentView = canvas
        canvas.layoutSubtreeIfNeeded()
        canvas.pdfView.layoutDocumentView()
        let page = try #require(model.document?.page(at: 0))
        let field = try #require(page.annotations.first { FormFields.isSignatureField($0) })
        let rect = canvas.convert(canvas.pdfView.convert(field.bounds, from: page), from: canvas.pdfView)
        canvas.clickedThrough(atWindowPoint: canvas.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil))
        #expect(model.signingField === field)

        let before = page.annotations.count
        model.sign(field, with: Mark.check.image(side: 64))
        #expect(model.signingField == nil)
        #expect(page.annotations.count == before + 1)
        #expect(document.isDocumentEdited)
    }

    // MARK: Form fields

    @Test func tabOrderGoesThroughEditableTextFields() throws {
        let url = folder.appending(path: "Form.pdf")
        try FormFixture.write(to: url)
        let pdf = try #require(PDFDocument(url: url))
        let order = FormTabbing.fields(in: pdf).map(\.widget.fieldName)
        // Text fields top to bottom; the read-only "id", checkboxes, radio buttons, lists and the signature are left out.
        #expect(order == ["name", "notes"])
        let name = try #require(FormFields.widgets(in: pdf).first { $0.fieldName == "name" })
        let notes = try #require(FormFields.widgets(in: pdf).first { $0.fieldName == "notes" })
        #expect(FormTabbing.next(after: name, in: pdf, backwards: false)?.widget === notes)
        #expect(FormTabbing.next(after: notes, in: pdf, backwards: false)?.widget === name, "wraps around")
        #expect(FormTabbing.next(after: name, in: pdf, backwards: true)?.widget === notes)
    }

    @Test func tabOrderOfStaggeredFieldsIsTheSameHoweverTheyAreListed() {
        // Each field 3 points lower and further left than the last: compared two by two, a and b share a row, b and c
        // share a row, but a and c don't, so the old comparison had no consistent order.
        let a = CGRect(x: 300, y: 700, width: 80, height: 20)
        let b = CGRect(x: 200, y: 697, width: 80, height: 20)
        let c = CGRect(x: 100, y: 694, width: 80, height: 20)
        let below = CGRect(x: 50, y: 600, width: 80, height: 20)
        let boxes = [a, b, c, below]
        let expected = [b, a, c, below] // row of a (a, b within 4 pt), then c, then the field below
        for permutation in [[0, 1, 2, 3], [3, 2, 1, 0], [2, 0, 3, 1], [1, 3, 0, 2]] {
            let given = permutation.map { boxes[$0] }
            #expect(FormTabbing.order(given).map { given[$0] } == expected)
        }
    }

    @Test func tabOrderReadsTwoColumnFormsRowByRow() {
        let leftTop = CGRect(x: 50, y: 700, width: 200, height: 20)
        let rightTop = CGRect(x: 320, y: 702, width: 200, height: 20)
        let leftNext = CGRect(x: 50, y: 660, width: 200, height: 20)
        let rightNext = CGRect(x: 320, y: 659, width: 200, height: 20)
        let boxes = [rightNext, leftNext, rightTop, leftTop]
        #expect(FormTabbing.order(boxes).map { boxes[$0] } == [leftTop, rightTop, leftNext, rightNext])
    }

    /// A form open in a canvas, the keyboard with the PDFView, and a stand-in for PDFKit's field editor over "name".
    private struct TabFixture {
        let document: PDFoundryDocument
        let canvas: ReaderCanvasView
        let window: NSWindow
        let editor: NSTextView

        func close() {
            editor.removeFromSuperview()
            TestCanvas.release(window)
            document.close()
        }

        /// The editor over "name" closes with `movement`.
        func end(_ movement: NSTextMovement) {
            NotificationCenter.default.post(name: NSText.didEndEditingNotification, object: editor,
                                            userInfo: ["NSTextMovement": movement.rawValue])
        }
    }

    private func tabFixture(focused: @escaping (String?) -> Void) throws -> TabFixture {
        let url = folder.appending(path: "Form.pdf")
        try FormFixture.write(to: url)
        let document = try PDFoundryDocument(contentsOf: url, ofType: "com.adobe.pdf")
        let model = try #require(document.model)
        let canvas = ReaderCanvasView(model: model)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        canvas.layoutSubtreeIfNeeded()
        canvas.pdfView.layoutDocumentView()
        let pdf = try #require(model.document)
        let page = try #require(pdf.page(at: 0))
        let name = try #require(FormFields.widgets(in: pdf).first { $0.fieldName == "name" })
        // A third text field, low on the page, so Tab and Shift-Tab from "name" land on different fields.
        let city = PDFAnnotation(bounds: CGRect(x: 72, y: 200, width: 300, height: 24), forType: .widget, withProperties: nil)
        city.widgetFieldType = .text
        city.fieldName = "city"
        page.addAnnotation(city)
        canvas.focusField = { widget, _ in focused(widget.fieldName) }
        // The test window is never key; the real check is `isKeyWindow && NSApp.isActive`.
        canvas.isActiveWindow = { true }
        let documentView = try #require(canvas.pdfView.documentView)
        let rect = documentView.convert(canvas.pdfView.convert(name.bounds, from: page), from: canvas.pdfView)
        let editor = NSTextView(frame: rect)
        documentView.addSubview(editor)
        // The editor has closed: the keyboard is back with the PDFView.
        window.makeFirstResponder(canvas.pdfView)
        return TabFixture(document: document, canvas: canvas, window: window, editor: editor)
    }

    @Test func tabOutOfAFieldMovesToTheNextOne() async throws {
        var focused: [String?] = []
        let fixture = try tabFixture { focused.append($0) }
        defer { fixture.close() }
        fixture.end(.tab)
        for _ in 0..<60 where focused.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(focused == ["notes"])

        // Shift-Tab goes back: from "name", the first field, round to the last one.
        fixture.end(.backtab)
        for _ in 0..<60 where focused.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(focused == ["notes", "city"])

        // Return or a click elsewhere moves nowhere.
        fixture.end(.return)
        try await Task.sleep(for: .milliseconds(400))
        #expect(focused.count == 2)
    }

    @Test func tabWorksWhenPDFKitLeavesTheKeyboardOnItsDocumentView() async throws {
        var focused: [String?] = []
        let fixture = try tabFixture { focused.append($0) }
        defer { fixture.close() }
        let documentView = try #require(fixture.canvas.pdfView.documentView)
        fixture.window.makeFirstResponder(documentView)
        #expect(fixture.window.firstResponder === documentView)
        fixture.end(.tab)
        for _ in 0..<60 where focused.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(focused == ["notes"])
    }

    @Test func tabDoesNotClickInAWindowThatIsNotActive() async throws {
        var focused: [String?] = []
        let fixture = try tabFixture { focused.append($0) }
        defer { fixture.close() }
        fixture.canvas.isActiveWindow = { false }
        fixture.end(.tab)
        try await Task.sleep(for: .milliseconds(400))
        #expect(focused.isEmpty)
    }

    @Test func tabDoesNotClickWhenSomethingElseTookTheKeyboard() async throws {
        var focused: [String?] = []
        let fixture = try tabFixture { focused.append($0) }
        defer { fixture.close() }
        // PDFKit (or the user) put the keyboard on another control: a checkbox, a list, the search field.
        let other = NSButton(checkboxWithTitle: "Agree", target: nil, action: nil)
        fixture.canvas.addSubview(other)
        defer { other.removeFromSuperview() }
        fixture.end(.tab)
        fixture.window.makeFirstResponder(other)
        try await Task.sleep(for: .milliseconds(400))
        #expect(focused.isEmpty)
    }

    @Test func tabDoesNotClickWhenPDFKitMovesOnLate() async throws {
        var focused: [String?] = []
        let fixture = try tabFixture { focused.append($0) }
        defer { fixture.close() }
        fixture.end(.tab)
        // PDFKit starts editing the next field by itself, slower than the first check.
        try await Task.sleep(for: .milliseconds(70))
        let late = NSTextView(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        fixture.canvas.pdfView.documentView?.addSubview(late)
        defer { late.removeFromSuperview() }
        fixture.window.makeFirstResponder(late)
        try await Task.sleep(for: .milliseconds(400))
        #expect(focused.isEmpty, "no second jump")
    }
}
