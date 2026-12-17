import AppKit
import PDFKit
import Testing
@testable import PDFoundry

/// The Mac versions of the shared view-geometry tests that are iOS-only (their fixed view points assume UIKit's
/// y-down PDFView). Here every point is worked out from the page with `view.convert(_:from: page)`, so the same
/// checks hold with the Mac's y-up PDFView.
@MainActor
struct MacGeometryTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("MacGeometryTests")
    }

    private func textFile(_ text: String = "Sign here please", pages: Int = 1, rotation: Int = 0, crop: CGRect? = nil) throws -> URL {
        try MarkupFixture.write(MarkupFixture.textPDF(Array(repeating: text, count: pages), rotation: rotation, crop: crop),
                                named: "Doc-\(UUID().uuidString).pdf", in: folder)
    }

    private func viewCentre(of annotation: PDFAnnotation, in view: PDFView) -> CGPoint {
        let rect = view.convert(annotation.bounds, from: annotation.page!)
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    /// `rect` given in page space, in the view.
    private func viewRect(_ rect: CGRect, on page: PDFPage, in view: PDFView) -> CGRect {
        view.convert(rect, from: page)
    }

    @Test func selectionOnRotatedCroppedPage() async throws {
        let crop = CGRect(x: 40, y: 60, width: 520, height: 680)
        let url = try textFile("", rotation: 90, crop: crop)
        let (model, view) = await MarkupFixture.open(url)
        let page = try #require(model.document?.page(at: 0))
        let pageFrame = view.convert(page.bounds(for: .cropBox), from: page)
        // Inside the (short, landscape) page in the view; y up on the Mac, so measured from the page frame's bottom.
        MarkupFixture.place(MarkupFixture.signature, in: model,
                            at: CGRect(x: pageFrame.minX + 40, y: pageFrame.minY + 30, width: 100, height: 40))
        let stamp = try #require(page.annotations.first)
        model.select(at: viewCentre(of: stamp, in: view))
        try #require(model.selectedAnnotation != nil)

        // Moved right and down on the screen: on the Mac, down is a smaller y.
        let shown = view.convert(stamp.bounds, from: page)
        let startFraction = MarkupFixture.displayedFraction(of: CGPoint(x: stamp.bounds.midX, y: stamp.bounds.midY), on: page)
        model.moveSelected(toViewRect: shown.offsetBy(dx: 120, dy: -30))
        let target = stamp.bounds
        let targetFraction = MarkupFixture.displayedFraction(of: CGPoint(x: target.midX, y: target.midY), on: page)
        #expect(targetFraction.x > startFraction.x + 0.1 && targetFraction.y > startFraction.y + 0.05, "right and down as the reader sees it")
        #expect(abs(view.convert(target, from: page).midX - shown.offsetBy(dx: 120, dy: -30).midX) < 1)

        let reloaded = try #require(PDFDocument(url: url)?.page(at: 0))
        #expect(reloaded.rotation == 90)
        let saved = try #require(reloaded.annotations.first)
        #expect(abs(saved.bounds.midX - target.midX) < 1 && abs(saved.bounds.midY - target.midY) < 1)
        let image = try #require(PageImage.image(of: reloaded, dpi: 72))
        let centre = try #require(MarkupFixture.darkCentre(image))
        let expected = MarkupFixture.displayedFraction(of: CGPoint(x: target.midX, y: target.midY), on: reloaded)
        #expect(abs(centre.x - expected.x) < 0.02, "x \(centre.x) vs \(expected.x)")
        #expect(abs(centre.y - expected.y) < 0.02, "y \(centre.y) vs \(expected.y)")
    }

    @Test func shapesAreRealAnnotations() async throws {
        let url = try textFile("")
        let (model, view) = await MarkupFixture.open(url)
        let page = try #require(model.document?.page(at: 0))

        // In page space, then into the view.
        let drags: [(ShapeKind, CGPoint, CGPoint)] = [
            (.rectangle, CGPoint(x: 40, y: 752), CGPoint(x: 140, y: 692)),
            (.ellipse, CGPoint(x: 200, y: 752), CGPoint(x: 300, y: 682)),
            (.line, CGPoint(x: 40, y: 592), CGPoint(x: 200, y: 532)),
            (.arrow, CGPoint(x: 220, y: 492), CGPoint(x: 330, y: 592)),
        ]
        for (kind, from, to) in drags {
            model.beginShape(kind, color: Mark.ink)
            model.commitShape(from: view.convert(from, from: page), to: view.convert(to, from: page))
            #expect(model.mode == .shaping, "the tool stays on to draw the next one")
        }
        model.cancelMode()
        #expect(page.annotations.count == 4)

        let reloaded = try #require(PDFDocument(url: url)?.page(at: 0))
        let marks = reloaded.annotations
        #expect(marks.compactMap(\.type) == ["Square", "Circle", "Line", "Line"])
        #expect(marks.allSatisfy(Annotations.isOurs))
        #expect(marks.allSatisfy(Annotations.isMovable))
        #expect(marks.allSatisfy { $0.border?.lineWidth == 2 })
        #expect(marks[2].endLineStyle == PDFLineStyle.none)
        #expect(marks[3].endLineStyle == .openArrow)
        #expect(abs(marks[0].bounds.minX - 40) < 1 && abs(marks[0].bounds.maxY - 752) < 1, "where it was dragged")

        // Drawn where they were dragged (page points, top-left image rows).
        let image = try #require(PageImage.image(of: reloaded, dpi: 72))
        let pixels = MarkupFixture.rgba(image)
        func isDark(near point: CGPoint) -> Bool {
            let cx = Int(point.x), cy = Int(792 - point.y)
            for dy in -3...3 { for dx in -3...3 {
                let x = cx + dx, y = cy + dy
                guard x >= 0, y >= 0, x < image.width, y < image.height else { continue }
                let o = (y * image.width + x) * 4
                if pixels[o] < 100 && pixels[o + 1] < 100 && pixels[o + 2] < 100 { return true }
            } }
            return false
        }
        #expect(isDark(near: CGPoint(x: 120, y: 562)), "the line's middle")
        #expect(isDark(near: CGPoint(x: 40, y: 722)), "the rectangle's left edge")
        #expect(!isDark(near: CGPoint(x: 90, y: 722)), "no fill")
    }

    @Test func anUnfinishedDragDoesNotLeakIntoTheNextMark() async throws {
        let url = try textFile(pages: 2)
        let (model, view) = await MarkupFixture.open(url)
        let page = try #require(model.document?.page(at: 0))
        // Both on the first page, worked out from its page space.
        MarkupFixture.place(MarkupFixture.signature, in: model, at: viewRect(CGRect(x: 60, y: 500, width: 120, height: 50), on: page, in: view))
        MarkupFixture.place(MarkupFixture.signature, in: model, at: viewRect(CGRect(x: 60, y: 300, width: 120, height: 50), on: page, in: view))
        try #require(page.annotations.count == 2)
        let first = page.annotations[0], second = page.annotations[1]
        let firstStart = first.bounds, secondStart = second.bounds

        model.select(at: viewCentre(of: first, in: view))
        model.dragSelected(toViewRect: view.convert(first.bounds, from: page).offsetBy(dx: 40, dy: 0))
        let firstMoved = first.bounds
        #expect(firstMoved != firstStart)

        model.select(at: viewCentre(of: second, in: view))
        #expect(model.selectedAnnotation?.annotation === second)
        model.dragSelected(toViewRect: view.convert(second.bounds, from: page).offsetBy(dx: 0, dy: 30))
        model.finishDrag()
        #expect(second.bounds != secondStart)
        #expect(first.bounds == firstMoved, "the first mark is not moved again")

        model.undo()
        #expect(second.bounds == secondStart)
        #expect(first.bounds == firstMoved)
        model.undo()
        #expect(first.bounds == firstStart, "the unfinished drag became its own step")
    }
}
