import PDFKit
import PencilKit
import SwiftUI
import Testing
import UIKit
@testable import PDFoundry

/// Turning the phone, or resizing an iPad window, while something is being drawn or placed.
@MainActor
struct RotationTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("RotationTests")
    }

    private nonisolated static let portrait = CGSize(width: 400, height: 860), landscape = CGSize(width: 860, height: 400)

    /// The reader's page view with the drawing canvas over it, as large as `size`.
    private func screen(_ model: ReaderModel, size: CGSize) async throws -> (UIWindow, UIView) {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: ZStack {
            PDFKitView(model: model, horizontal: false)
            DrawingCanvas(model: model)
        }.ignoresSafeArea())
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.addChild(host)
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        host.view.frame = CGRect(origin: .zero, size: size)
        try await rest(host.view)
        return (window, host.view)
    }

    private func rest(_ view: UIView) async throws {
        for _ in 0..<8 {
            view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func canvas(in view: UIView) -> PKCanvasView? {
        view as? PKCanvasView ?? view.subviews.lazy.compactMap { canvas(in: $0) }.first
    }

    @Test(arguments: [[landscape], [landscape, portrait]])
    func aDrawingStaysOnThePageWhenTheScreenTurns(turns: [CGSize]) async throws {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["One", "Two", "Three"]), named: "Turn.pdf", in: folder)
        let model = ReaderModel(url: url)
        await model.load()
        let document = try #require(model.document), page = try #require(document.page(at: 0))
        model.beginDrawing()
        let (window, view) = try await screen(model, size: Self.portrait)
        defer { window.isHidden = true }
        let pdfView = try #require(model.pdfView), canvas = try #require(canvas(in: view))

        // Drawn from (200, 600) to (400, 600) on the first page.
        func inCanvas(_ point: CGPoint) -> CGPoint {
            pdfView.convert(point, from: page).applying(model.drawingTransform.inverted())
        }
        let from = CGPoint(x: 200, y: 600), to = CGPoint(x: 400, y: 600)
        canvas.drawing = PKDrawing(strokes: [MarkupFixture.stroke(from: inCanvas(from), to: inCanvas(to))])
        try await rest(view)

        for size in turns {
            view.frame = CGRect(origin: .zero, size: size)
            try await rest(view)
            let shown = pdfView.convert(from, from: page), drawn = CGPoint(x: canvas.drawing.bounds.minX, y: canvas.drawing.bounds.midY).applying(model.drawingTransform)
            #expect(abs(shown.x - drawn.x) < 12 && abs(shown.y - drawn.y) < 12, "\(size): the page has it at \(shown), the canvas at \(drawn)")
        }
        model.commitDrawing()
        #expect(document.page(at: 1)?.annotations.isEmpty == true)
        let bounds = try #require(page.annotations.first).bounds
        #expect(abs(bounds.midX - 300) < 8 && abs(bounds.midY - 600) < 8 && abs(bounds.width - 200) < 40, "\(bounds)")
    }

    @Test func anItemBeingPlacedStaysOnTheScreenWhenItTurns() async throws {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["One"]), named: "Place.pdf", in: folder)
        let (model, _) = await MarkupFixture.open(url)
        model.beginPlacing(mark: .check)
        model.layPlacement(in: Self.portrait)
        let size = try #require(model.placement?.rect).size
        model.placement?.rect.origin = CGPoint(x: 40, y: 780)
        let area = CGRect(origin: .zero, size: Self.landscape).insetBy(dx: 0, dy: 60)
        model.keepPlacement(inside: area)
        let rect = try #require(model.placement?.rect)
        #expect(area.contains(rect), "\(rect)")
        #expect(MarkupFixture.same(CGRect(origin: .zero, size: size), CGRect(origin: .zero, size: rect.size)), "it keeps its size")
        model.keepPlacement(inside: area)
        #expect(model.placement?.rect == rect, "what is on the screen stays where it is")
    }

    @Test func aLargeItemFitsTheTurnedScreenAndThenStaysWhereItIsPut() async throws {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["One"]), named: "Large.pdf", in: folder)
        let (model, view) = await MarkupFixture.open(url)
        model.beginPlacing(signature: MarkupFixture.signature)
        model.layPlacement(in: Self.portrait)
        let aspect = try #require(model.placement?.aspect)
        model.placement?.rect = CGRect(x: 20, y: 300, width: 800 * aspect, height: 800)
        let area = CGRect(origin: .zero, size: Self.landscape).insetBy(dx: 0, dy: 60)
        model.keepPlacement(inside: area)
        let rect = try #require(model.placement?.rect)
        #expect(area.insetBy(dx: -0.5, dy: -0.5).contains(rect) && abs(rect.width / rect.height - aspect) < 0.01, "\(rect)")

        // Put at the very bottom by hand, then the page is zoomed: it stays around the same point.
        model.placementMovedByHand()
        model.placement?.rect.origin.y = 390
        let middle = try #require(model.placement?.rect).midY
        view.scaleFactor *= 1.2
        model.viewportTick += 1
        #expect(abs(try #require(model.placement?.rect).midY - middle) < 0.5)
    }
}
