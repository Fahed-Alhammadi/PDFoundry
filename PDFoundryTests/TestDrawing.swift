import CoreGraphics
import Foundation
import PDFKit
@testable import PDFoundry
#if os(iOS)
import UIKit

// On iOS the tests draw their fixtures with UIKit's renderers, exactly as before the Mac target existed.
typealias TestPDFRenderer = UIGraphicsPDFRenderer
typealias TestImageRenderer = UIGraphicsImageRenderer
typealias TestImageRendererFormat = UIGraphicsImageRendererFormat
#else
import AppKit

// The part of UIKit's renderers the shared tests use, for macOS: origin top left, AppKit drawing (`setFill`,
// `NSString.draw`) goes into the page or picture.

/// Like `UIGraphicsImageRendererFormat`. A Retina scale by default, as a Mac's screen.
final class TestImageRendererFormat {
    var scale: CGFloat = 2
    var opaque = false
}

/// Like `UIGraphicsImageRenderer`.
final class TestImageRenderer {
    final class Context {
        let cgContext: CGContext

        init(_ cgContext: CGContext) {
            self.cgContext = cgContext
        }

        /// Fills `rect` with the current fill colour.
        func fill(_ rect: CGRect) {
            rect.fill()
        }
    }

    private let size: CGSize
    private let format: TestImageRendererFormat

    init(size: CGSize, format: TestImageRendererFormat = TestImageRendererFormat()) {
        self.size = size
        self.format = format
    }

    func image(actions: (Context) -> Void) -> NSImage {
        ImageRenderer.image(size: size, scale: format.scale, opaque: format.opaque) { actions(Context($0)) }
    }
}

/// Like `UIGraphicsPDFRenderer`: every page has the renderer's bounds.
final class TestPDFRenderer {
    final class Context {
        let cgContext: CGContext
        private let bounds: CGRect
        fileprivate var pageOpen = false

        fileprivate init(_ cgContext: CGContext, bounds: CGRect) {
            self.cgContext = cgContext
            self.bounds = bounds
        }

        func beginPage() {
            endPage()
            cgContext.beginPDFPage(nil)
            pageOpen = true
            cgContext.translateBy(x: 0, y: bounds.height)
            cgContext.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cgContext, flipped: true)
        }

        fileprivate func endPage() {
            guard pageOpen else { return }
            cgContext.endPDFPage()
            pageOpen = false
        }
    }

    private let bounds: CGRect

    init(bounds: CGRect) {
        self.bounds = bounds
    }

    func pdfData(actions: (Context) -> Void) -> Data {
        let data = NSMutableData()
        var box = bounds
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        NSGraphicsContext.saveGraphicsState()
        let context = Context(pdf, bounds: bounds)
        actions(context)
        context.endPage()
        NSGraphicsContext.restoreGraphicsState()
        pdf.closePDF()
        return data as Data
    }
}

extension NSView {
    /// UIKit's name, so the shared fixtures lay out their PDFView the same way on both.
    func layoutIfNeeded() {
        layoutSubtreeIfNeeded()
    }
}
#endif

extension PlatformImage {
    /// Whether any pixel inside `rect` (page space of an unrotated media box drawn into this image) is dark.
    /// Works for the rotated page too, by mapping through the page's own display transform.
    func hasDarkPixel(inPageRect rect: CGRect, page: PDFPage) -> Bool {
        guard let cgImage = cgImageValue else { return false }
        let width = cgImage.width, height = cgImage.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Page space to image pixels (origin top-left), including the page's rotation.
        let box = page.bounds(for: .mediaBox)
        let transform = page.transform(for: .mediaBox)
        let display = rect.applying(transform)
        let shown = box.applying(transform)
        let sx = CGFloat(width) / shown.width, sy = CGFloat(height) / shown.height
        let minX = Int((display.minX - shown.minX) * sx), maxX = Int((display.maxX - shown.minX) * sx)
        let minRow = Int((shown.maxY - display.maxY) * sy), maxRow = Int((shown.maxY - display.minY) * sy)
        for row in max(0, minRow)..<min(height, maxRow) {
            for column in max(0, minX)..<min(width, maxX) {
                let offset = (row * width + column) * 4
                if data[offset] < 90 && data[offset + 1] < 90 && data[offset + 2] < 90 && data[offset + 3] > 200 { return true }
            }
        }
        return false
    }
}
