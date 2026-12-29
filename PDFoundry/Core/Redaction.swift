import PDFKit
import UIKit

/// Redaction: each page with boxes is replaced by a picture of itself (page content, marks and form fields drawn,
/// at 300 dpi, lossless) with solid black boxes painted on, and no annotations or fields of its own. The picture
/// shows what the crop box shows; what the crop hides is not in it. The page's size, crop box, rotation and place
/// in the document stay. Nothing of the old page is written again: PDFKit writes
/// the whole file from the document as it now is, so the old page's content, fonts and marks are gone from it.
enum Redaction {
    nonisolated static let dpi: CGFloat = 300
    /// About 17 million pixels (68 MB in memory): a Letter or A4 page fits at 300 dpi; larger pages get a lower one.
    nonisolated static let maximumPixels: CGFloat = 17_000_000

    /// The resolution a page of `size` points is redacted at: 300 dpi, or less so the picture stays under the cap.
    nonisolated static func dpi(for size: CGSize) -> CGFloat {
        PageImage.dpi(dpi, for: size, maximumPixels: maximumPixels)
    }

    /// The redacted page for each page index with boxes. Nothing in `document` changes. Stops at the first page that can't
    /// be made, so fewer pages than asked for means that one failed. Throws `CancellationError` when the task is
    /// cancelled. `progress` is told after each page.
    ///
    /// The pages are drawn away from the main thread, so the screen stays live. PDFKit's objects on the screen belong to the
    /// main thread, so they are drawn from a copy: the document as it would be saved, read again.
    static func replacements(in document: PDFDocument, password: String?, boxes: [Int: [CGRect]],
                             progress: (Int, Int) -> Void) async throws -> [(Int, PDFPage)] {
        guard let data = OCR.savedBytes(document, password: password) else { return [] }
        let copy = Copy(data: data, password: password)
        guard await copy.pageCount == document.pageCount else { return [] }
        var results: [(Int, PDFPage)] = []
        for (step, index) in boxes.keys.sorted().enumerated() {
            try Task.checkCancellation()
            guard let page = document.page(at: index), let rects = boxes[index], !rects.isEmpty else { return results }
            let media = page.bounds(for: .mediaBox), crop = page.bounds(for: .cropBox)
            guard let bytes = await copy.redacted(index, media: media, crop: crop, boxes: rects),
                  let made = PDFOperations.detachedPage(from: bytes) else { return results }
            for box in [PDFDisplayBox.cropBox, .bleedBox, .trimBox, .artBox] {
                made.setBounds(page.bounds(for: box), for: box)
            }
            made.rotation = page.rotation
            results.append((index, made))
            progress(step + 1, boxes.count)
        }
        try Task.checkCancellation()
        return results
    }

    /// The copy the pages are drawn from. An actor, so its document is only ever used by one thread at a time, and never by
    /// the main one.
    private actor Copy {
        private let data: Data
        private let password: String?
        private lazy var document: PDFDocument? = {
            guard let document = PDFDocument(data: data) else { return nil }
            if document.isLocked { document.unlock(withPassword: password ?? "") }
            guard !document.isLocked else { return nil }
            // Else a ticked box could be drawn empty.
            FormFields.repair(document)
            return document
        }()

        init(data: Data, password: String?) {
            self.data = data
            self.password = password
        }

        /// Nil when the copy can't be read.
        var pageCount: Int? { document?.pageCount }

        /// A one-page PDF of `media`'s size with nothing in it but a picture of what `crop` shows, the boxes blacked out.
        func redacted(_ index: Int, media: CGRect, crop: CGRect, boxes: [CGRect]) -> Data? {
            // A pool for each page, so that what drawing one leaves behind doesn't add up over many pages.
            autoreleasepool {
                guard media.width > 0, media.height > 0, crop.width > 0, crop.height > 0, let page = document?.page(at: index) else { return nil }
                // Exactly the part of the page the boxes were drawn on, unrotated: the new page carries the same rotation,
                // so it shows the same way.
                page.setBounds(media, for: .mediaBox)
                page.setBounds(crop, for: .cropBox)
                page.rotation = 0
                guard let image = Redaction.picture(of: page, crop: crop, boxes: boxes) else { return nil }

                let data = NSMutableData()
                var box = media
                guard let consumer = CGDataConsumer(data: data as CFMutableData),
                      let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
                context.beginPDFPage([kCGPDFContextMediaBox as String: NSValue.platformRect(media)] as CFDictionary)
                context.interpolationQuality = .high
                context.draw(image, in: crop)
                context.endPDFPage()
                context.closePDF()
                return data as Data
            }
        }
    }

    /// What the crop box of an unrotated page shows, drawn with its marks and fields, with the boxes painted black.
    private nonisolated static func picture(of page: PDFPage, crop: CGRect, boxes: [CGRect]) -> CGImage? {
        let scale = dpi(for: crop.size) / 72
        let width = max(1, Int((crop.width * scale).rounded())), height = max(1, Int((crop.height * scale).rounded()))
        // Opaque RGB: the picture has no transparency to keep.
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / crop.width, y: CGFloat(height) / crop.height)
        PageImage.draw(page, box: .cropBox, to: context)

        context.translateBy(x: -crop.minX, y: -crop.minY)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for box in boxes { context.fill(box) }
        return context.makeImage()
    }
}
