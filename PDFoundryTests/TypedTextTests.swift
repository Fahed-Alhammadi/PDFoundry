import PDFKit
import Testing
import UIKit
@testable import PDFoundry

/// Text typed onto a page: its size, how it stands on turned pages, and changing it afterwards.
@MainActor
struct TypedTextTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("TypedTextTests")
    }

    private func open(rotation: Int = 0, crop: CGRect? = nil) async throws -> (ReaderModel, PDFView, PDFPage, URL) {
        let url = try MarkupFixture.write(MarkupFixture.textPDF([""], rotation: rotation, crop: crop), named: "Form \(rotation).pdf", in: folder)
        let (model, view) = await MarkupFixture.open(url)
        return (model, view, try #require(model.document?.page(at: 0)), url)
    }

    /// Places text as the user does: the overlay lays it out, then Place.
    private func place(_ text: String, size: CGFloat = 12, color: TypedText.Ink = .black, in model: ReaderModel) {
        model.beginPlacing(text: text, size: size, color: color)
        model.layPlacement(in: CGSize(width: 390, height: 800))
        model.commitPlacement()
    }

    /// The dark part of the page as it is shown, cut out.
    private func ink(_ page: PDFPage) throws -> CGImage {
        let image = try #require(PageImage.image(of: page, dpi: 144))
        let pixels = MarkupFixture.rgba(image)
        var left = image.width, right = -1, top = image.height, bottom = -1
        for y in 0..<image.height {
            for x in 0..<image.width where pixels[(y * image.width + x) * 4 + 1] < 140 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        try #require(right >= left, "nothing is drawn")
        return try #require(image.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)))
    }

    /// The same words, upright and as large, whatever the page's rotation.
    private func looksLike(_ a: CGImage, _ b: CGImage, scale: CGFloat = 1) -> Bool {
        guard abs(CGFloat(a.width) - CGFloat(b.width) * scale) <= 4, abs(CGFloat(a.height) - CGFloat(b.height) * scale) <= 4 else { return false }
        func small(_ image: CGImage) -> [Double] {
            // A coarse picture, so a shift of a pixel doesn't matter.
            let columns = 24, rows = 6
            let context = CGContext(data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            let pixels = MarkupFixture.rgba(context.makeImage()!)
            return stride(from: 0, to: pixels.count, by: 4).map { Double(pixels[$0]) }
        }
        let x = small(a), y = small(b)
        return zip(x, y).map { abs($0 - $1) }.reduce(0, +) / Double(x.count) < 22
    }

    @Test func theUprightCheckTellsAnUpsideDownText() async throws {
        let (model, _, page, _) = try await open()
        place("Approved LLL", in: model)
        let upright = try ink(page)
        page.rotation = 180
        #expect(!looksLike(try ink(page), upright))
    }

    @Test(arguments: ["5", "Apartment 12B, 240 Palm Street"])
    func textStartsAt12PointsWhateverItsLength(text: String) async throws {
        let (model, view, page, _) = try await open()
        place(text, in: model)
        let mark = try #require(page.annotations.first)
        #expect(abs(mark.bounds.height - (12 * 1.2 + 4)) < 0.5, "\(mark.bounds)")
        #expect(TypedText(mark) == TypedText(text: text))
        #expect(view.scaleFactor < 0.9, "the page is shown smaller than it is, so the size is not the screen's")
    }

    @Test func aCheckStarts14PointsHigh() async throws {
        let (model, view, page, _) = try await open()
        for (index, mark) in Mark.allCases.enumerated() {
            model.beginPlacing(mark: mark)
            model.layPlacement(in: CGSize(width: 390, height: 800))
            model.commitPlacement()
            #expect(abs(page.annotations[index].bounds.height - 14) < 0.5)
        }
        #expect(!page.annotations[0].bounds.intersects(page.annotations[1].bounds), "the next one starts beside it")
        // A finger that lands beside such a small mark still takes it.
        let shown = view.convert(page.annotations[0].bounds, from: page)
        model.select(at: CGPoint(x: shown.minX - 12, y: shown.midY))
        #expect(model.selectedAnnotation?.annotation === page.annotations[0])
        model.select(at: CGPoint(x: shown.minX - 30, y: shown.midY))
        #expect(model.selectedAnnotation == nil)
    }

    @Test(arguments: [CGSize(width: 300, height: 120), CGSize(width: 90, height: 180)])
    func initialsStartWellBelowASignature(size: CGSize) async throws {
        let (model, _, page, _) = try await open()
        let image = UIGraphicsImageRenderer(size: size).image { $0.fill(CGRect(origin: .zero, size: size)) }
        model.beginPlacing(initials: image)
        model.layPlacement(in: CGSize(width: 390, height: 800))
        model.commitPlacement()
        let initials = try #require(page.annotations.first).bounds, width = page.bounds(for: .cropBox).width
        #expect(initials.width < width * 0.19 && initials.height < width * 0.1, "\(initials)")
        #expect(max(initials.width, initials.height) > 40, "still easy to read")
        #expect(abs(initials.width / initials.height - size.width / size.height) < 0.05)
    }

    @Test func initialsFitTheScreenOnAPageZoomedFarIn() async throws {
        let (model, view, _, _) = try await open()
        view.scaleFactor = 5
        let size = CGSize(width: 300, height: 100)
        model.beginPlacing(initials: UIGraphicsImageRenderer(size: size).image { $0.fill(CGRect(origin: .zero, size: size)) })
        model.layPlacement(in: view.bounds.size)
        let rect = try #require(model.placement?.rect)
        #expect(rect.width > 40 && rect.width <= view.bounds.width / 2 + 1, "\(rect) in \(view.bounds)")
        #expect(view.bounds.contains(rect))
        #expect(abs(rect.width / rect.height - 3) < 0.05)
    }

    /// PDFKit draws typed text and stamps in layers of their own, with one pixel for each point of the page.
    @Test func marksAreAsSharpAsTheScreenAlsoZoomedInAndOpenedAgain() async throws {
        let (model, _, _, url) = try await open()
        place("Sharp", in: model)
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: 80, y: 500, width: 150, height: 60))

        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func markLayers(_ layer: CALayer) -> [CALayer] {
            (layer.magnificationFilter == .nearest ? [layer] : []) + (layer.sublayers ?? []).flatMap(markLayers)
        }
        for document in [model.document, PDFDocument(url: url)] {
            let view = ReaderPDFView(frame: window.bounds)
            view.autoScales = true
            view.document = document
            window.rootViewController?.view.addSubview(view)
            for zoom in [1.0, 2.5] {
                view.scaleFactor = view.scaleFactorForSizeToFit * zoom
                let wanted = view.scaleFactor * view.traitCollection.displayScale
                func scales() -> [CGFloat] { (view.documentView.map { markLayers($0.layer) } ?? []).map(\.contentsScale) }
                for _ in 0..<60 where scales().count < 2 || scales().contains(where: { abs($0 - wanted) > 0.01 }) {
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(scales().count == 2 && scales().allSatisfy { abs($0 - wanted) < 0.01 }, "\(scales()), not \(wanted)")
                // Asked to redraw, they do it without waiting for a touch.
                view.documentView.map { markLayers($0.layer) }?.forEach { $0.contentsScale = 1 }
                try await Task.sleep(for: .seconds(1))
                let layers = view.documentView.map { markLayers($0.layer) } ?? []
                #expect(layers.count == 2 && layers.allSatisfy { abs($0.contentsScale - wanted) < 0.01 && !$0.needsDisplay() })
            }
            view.removeFromSuperview()
        }
    }

    @Test func theItemKeepsItsSizeOnThePageWhileThePageIsZoomed() async throws {
        let (model, view, page, _) = try await open()
        model.beginPlacing(text: "Zoom")
        model.layPlacement(in: CGSize(width: 390, height: 800))
        view.scaleFactor *= 2
        view.layoutIfNeeded()
        model.viewportTick += 1
        model.commitPlacement()
        #expect(TypedText(try #require(page.annotations.first))?.size == 12)
    }

    @Test(arguments: [90, 180, 270], [nil, CGRect(x: 40, y: 60, width: 500, height: 640)] as [CGRect?])
    func textStandsUprightOnTurnedPages(rotation: Int, crop: CGRect?) async throws {
        let words = "Approved LLL\nSecond line"
        let (straight, _, straightPage, _) = try await open()
        place(words, in: straight)
        let wanted = try ink(straightPage)

        let (model, view, page, url) = try await open(rotation: rotation, crop: crop)
        func saved() throws -> PDFPage { try #require(PDFDocument(url: url)?.page(at: 0)) }
        func reselect(_ model: ReaderModel, _ page: PDFPage) throws {
            model.selectedAnnotation = AnnotationSelection(annotation: try #require(page.annotations.first), page: page)
        }
        place(words, in: model)
        #expect(looksLike(try ink(page), wanted), "placed")
        #expect(looksLike(try ink(saved()), wanted), "saved")

        try reselect(model, page)
        let frame = try #require(model.selectionFrame)
        model.dragSelected(toViewRect: frame.offsetBy(dx: 30, dy: -20))
        model.finishDrag()
        #expect(looksLike(try ink(saved()), wanted), "moved")
        #expect(model.selectedAnnotation?.typed?.size == 12, "moving doesn't change the size")

        model.nudgeSelected(factor: 2)
        #expect(looksLike(try ink(saved()), wanted, scale: 2), "resized")
        #expect(model.selectedAnnotation?.typed?.size == 24)
        _ = view

        // Opened again: moved, resized and edited there.
        let (again, _) = await MarkupFixture.open(url)
        let reopened = try #require(again.document?.page(at: 0))
        try reselect(again, reopened)
        #expect(again.selectedAnnotation?.typed == TypedText(text: words, size: 24))
        again.nudgeSelected(CGSize(width: -10, height: 10), factor: 0.5)
        #expect(looksLike(try ink(saved()), wanted), "resized after reopening")
        try reselect(again, reopened)
        #expect(again.selectedAnnotation?.typed?.size == 12)
        again.updateText(try #require(again.selectedAnnotation), to: TypedText(text: "Approved LLL", size: 12))
        #expect(reopened.annotations.count == 1)

        let (other, _, otherPage, _) = try await open()
        place("Approved LLL", in: other)
        #expect(looksLike(try ink(saved()), try ink(otherPage)), "edited")
    }

    @Test func aTextIsWrittenWithItsSizeAndColour() async throws {
        let (model, _, _, url) = try await open()
        place("First\nالسطر الثاني", size: 18, color: .blue, in: model)
        let mark = try #require(PDFDocument(url: url)?.page(at: 0)?.annotations.first)
        #expect(mark.type == "FreeText" && Annotations.isOurs(mark))
        #expect(mark.contents == "First\nالسطر الثاني")
        #expect((mark.value(forAnnotationKey: Annotations.textSizeKey) as? NSNumber)?.doubleValue == 18)
        #expect((mark.value(forAnnotationKey: Annotations.textColorKey) as? String) == "/blue")
        #expect(TypedText(mark) == TypedText(text: "First\nالسطر الثاني", size: 18, color: .blue))
    }

    @Test func editingIsOneUndoStepAndKeepsThePlace() async throws {
        let (model, view, page, url) = try await open()
        place("Aprtment 5", in: model)
        let first = try #require(page.annotations.first)
        model.select(at: { let r = view.convert(first.bounds, from: page); return CGPoint(x: r.midX, y: r.midY) }())
        model.updateText(try #require(model.selectedAnnotation), to: TypedText(text: "Apartment 5\nDubai", size: 14, color: .red))
        let second = try #require(page.annotations.first)
        #expect(page.annotations.count == 1 && second !== first)
        #expect(abs(second.bounds.minX - first.bounds.minX) < 0.5 && abs(second.bounds.maxY - first.bounds.maxY) < 0.5)
        #expect(model.selectedAnnotation?.annotation === second)
        func saved() -> TypedText? { PDFDocument(url: url)?.page(at: 0)?.annotations.first.flatMap(TypedText.init) }
        #expect(saved() == TypedText(text: "Apartment 5\nDubai", size: 14, color: .red))
        model.undo()
        #expect(saved()?.text == "Aprtment 5")
        model.redo()
        #expect(saved()?.text == "Apartment 5\nDubai")
        let count = page.annotations.count
        model.updateText(AnnotationSelection(annotation: page.annotations[0], page: page), to: TypedText(text: "  \n"))
        #expect(page.annotations.count == count && saved()?.text == "Apartment 5\nDubai", "empty text changes nothing")
    }

    /// Text as builds before this one made it: PDFKit's own, on one line, with no size or colour beside it.
    @Test func olderTextCanBeMovedEditedAndDeleted() async throws {
        let (_, _, _, url) = try await open()
        let document = try #require(PDFDocument(url: url)), page = try #require(document.page(at: 0))
        let old = PDFAnnotation(bounds: CGRect(x: 100, y: 500, width: 160, height: 32), forType: .freeText, withProperties: nil)
        old.contents = "Old text"
        old.font = UIFont(name: "Helvetica", size: 32 * 0.62)
        old.fontColor = .black
        old.color = .clear
        Annotations.tag(old)
        page.addAnnotation(old)
        #expect(document.write(to: url))

        let (model, _) = await MarkupFixture.open(url)
        let opened = try #require(model.document?.page(at: 0))
        let before = try ink(opened)
        func select() throws { model.selectedAnnotation = AnnotationSelection(annotation: try #require(opened.annotations.first), page: opened) }
        try select()
        #expect(model.selectedAnnotation?.isMovable == true)
        model.nudgeSelected(CGSize(width: 40, height: 40))
        #expect(looksLike(try ink(try #require(PDFDocument(url: url)?.page(at: 0))), before), "moved")
        #expect(model.selectedAnnotation?.typed == TypedText(text: "Old text", size: 20))
        model.updateText(try #require(model.selectedAnnotation), to: TypedText(text: "New text", size: 20))
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.first?.contents == "New text")
        try select()
        model.deleteSelectedAnnotation()
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.isEmpty == true)
    }

    @Test func aSignatureHasNoEdit() async throws {
        let (model, _, page, _) = try await open()
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: 80, y: 300, width: 150, height: 60))
        #expect(TypedText(try #require(page.annotations.first)) == nil)
    }

    @Test func aLongLineWrapsInsteadOfLeavingThePage() async throws {
        let (model, _, page, _) = try await open()
        let long = String(repeating: "word ", count: 60).trimmingCharacters(in: .whitespaces)
        place(long, in: model)
        let mark = try #require(page.annotations.first)
        #expect(page.bounds(for: .cropBox).contains(mark.bounds))
        #expect(TypedText(mark) == TypedText(text: long), "12 pt, and the typed text without line breaks")
    }

    @Test func anItemStaysOnThePage() async throws {
        let (model, view, page, _) = try await open(rotation: 90)
        // A page on its side leaves the lower part of the screen empty.
        model.beginPlacing(text: "Below")
        model.placement?.rect = CGRect(x: 100, y: view.convert(page.bounds(for: .cropBox), from: page).maxY + 100, width: 60, height: 20)
        model.commitPlacement()
        #expect(page.bounds(for: .cropBox).insetBy(dx: -0.01, dy: -0.01).contains(try #require(page.annotations.first).bounds))
    }

    @Test func aDuplicatedPageKeepsItsText() async throws {
        let (model, _, page, url) = try await open(rotation: 90)
        place("Copy me", in: model)
        let wanted = try ink(page)
        model.duplicatePages([0])
        let copy = try #require(PDFDocument(url: url)?.page(at: 1))
        #expect(looksLike(try ink(copy), wanted))
        #expect(looksLike(try ink(try #require(model.document?.page(at: 1))), wanted))
        #expect(copy.annotations.first.flatMap(TypedText.init) == TypedText(text: "Copy me"))
    }

    @Test func theSizeListHasTheTextsOwnSize() {
        #expect(TextSheet.sizes(with: 12) == [8, 10, 12, 14, 18, 24, 36])
        #expect(TextSheet.sizes(with: 19.8) == [8, 10, 12, 14, 18, 19.8, 24, 36])
    }
}
