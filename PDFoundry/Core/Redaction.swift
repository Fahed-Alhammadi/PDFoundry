import PDFKit
import UIKit

/// Redaction: each page with boxes is replaced by a picture of itself (page content, marks and form fields drawn,
/// at 300 dpi, lossless) with solid black boxes painted on, and no annotations or fields of its own. The picture
/// shows what the crop box shows; what the crop hides is not in it. The page's size, crop box, rotation and place
/// in the document stay. Nothing of the old page is written again: PDFKit writes
/// the whole file from the document as it now is, so the old page's content, fonts and marks are gone from it.
enum Redaction {
    static let dpi: CGFloat = 300
    /// About 17 million pixels (68 MB in memory): a Letter or A4 page fits at 300 dpi; larger pages get a lower one.
    static let maximumPixels: CGFloat = 17_000_000

    /// The resolution a page of `size` points is redacted at: 300 dpi, or less so the picture stays under the cap.
    static func dpi(for size: CGSize) -> CGFloat {
        PageImage.dpi(dpi, for: size, maximumPixels: maximumPixels)
    }

    /// The redacted page for each page index with boxes, without changing the document.
    static func replacements(in document: PDFDocument, boxes: [Int: [CGRect]]) -> [(Int, PDFPage)] {
        boxes.keys.sorted().compactMap { index in
            // A pool for each page, so that what drawing one leaves behind doesn't add up over many pages.
            autoreleasepool {
                guard let page = document.page(at: index), let rects = boxes[index], !rects.isEmpty,
                      let redacted = redactedPage(page, boxes: rects) else { return nil }
                return (index, redacted)
            }
        }
    }

    /// A new page that looks like `page` with `boxes` blacked out, and is only an image.
    static func redactedPage(_ page: PDFPage, boxes: [CGRect]) -> PDFPage? {
        let media = page.bounds(for: .mediaBox)
        let crop = page.bounds(for: .cropBox)
        guard media.width > 0, media.height > 0, crop.width > 0, crop.height > 0,
              let image = picture(of: page, crop: crop, boxes: boxes) else { return nil }

        let data = NSMutableData()
        var box = media
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage([kCGPDFContextMediaBox as String: NSValue.platformRect(media)] as CFDictionary)
        context.interpolationQuality = .high
        context.draw(image, in: crop)
        context.endPDFPage()
        context.closePDF()

        guard let made = PDFOperations.detachedPage(from: data as Data) else { return nil }
        for box in [PDFDisplayBox.cropBox, .bleedBox, .trimBox, .artBox] {
            made.setBounds(page.bounds(for: box), for: box)
        }
        made.rotation = page.rotation
        return made
    }

    /// What the page's crop box shows, unrotated, drawn with its marks and fields, with the boxes painted black.
    private static func picture(of page: PDFPage, crop: CGRect, boxes: [CGRect]) -> CGImage? {
        let scale = dpi(for: crop.size) / 72
        let width = max(1, Int((crop.width * scale).rounded())), height = max(1, Int((crop.height * scale).rounded()))
        // Opaque RGB: the picture has no transparency to keep.
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(PlatformColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / crop.width, y: CGFloat(height) / crop.height)

        // Drawn unrotated: the new page carries the same rotation, so it shows the same way.
        let rotation = page.rotation
        page.rotation = 0
        PageImage.draw(page, box: .cropBox, to: context)
        page.rotation = rotation

        context.translateBy(x: -crop.minX, y: -crop.minY)
        context.setFillColor(PlatformColor.black.cgColor)
        for box in boxes { context.fill(box) }
        return context.makeImage()
    }
}
