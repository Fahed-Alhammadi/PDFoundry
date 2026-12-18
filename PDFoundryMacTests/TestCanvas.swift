import AppKit
import PDFKit
@testable import PDFoundry

/// The reader's page view in a test window, and the way to let go of it. A page view left holding its document keeps
/// PDFKit working on it after the test (the suite opens many), so every test releases what it made.
@MainActor
enum TestCanvas {
    /// The page view for `model` in an off-screen window of its own, laid out.
    static func make(for model: ReaderModel, size: CGSize = CGSize(width: 600, height: 800)) -> (ReaderCanvasView, NSWindow) {
        let canvas = ReaderCanvasView(model: model)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        canvas.layoutSubtreeIfNeeded()
        canvas.pdfView.layoutDocumentView()
        return (canvas, window)
    }

    /// Every page view in `window` drops its document, the window's content is removed, and the window is closed.
    static func release(_ window: NSWindow) {
        if let content = window.contentView {
            for pdfView in pdfViews(in: content) { pdfView.document = nil }
        }
        window.contentView = nil
        window.close()
    }

    private static func pdfViews(in view: NSView) -> [PDFView] {
        (view as? PDFView).map { [$0] } ?? view.subviews.flatMap { pdfViews(in: $0) }
    }
}
