import CoreGraphics
import Foundation
import PDFKit
@testable import PDFoundry
import UIKit

// The tests draw their fixtures with UIKit's renderers.
typealias TestPDFRenderer = UIGraphicsPDFRenderer
typealias TestImageRenderer = UIGraphicsImageRenderer
typealias TestImageRendererFormat = UIGraphicsImageRendererFormat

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
