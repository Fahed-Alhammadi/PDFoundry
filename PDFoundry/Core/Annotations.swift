import PDFKit
import UIKit

/// Which annotations PDFoundry made, and what the reader lets the user do with each one.
///
/// Every mark the app adds is tagged with the app-private key `/PDFoundry true`. PDFKit writes custom keys set with
/// `setValue(_:forAnnotationKey:)` and reads them back (checked in `SelectionTests`); it does not write `/NM`, so the
/// tag is the key. `/NM` starting with `pdfoundry-` is still accepted, as the other apps also set it.
nonisolated enum Annotations {
    static let tagKey = PDFAnnotationKey(rawValue: "/PDFoundry")
    /// Page numbers and watermarks: tagged, but locked in place (not selectable, movable or deletable).
    static let pageStampKey = PDFAnnotationKey(rawValue: "/PDFoundryPageStamp")
    static let namePrefix = "pdfoundry-"
    /// Typed text keeps its size (a number) and colour (a name) beside its /Contents, in every PDFoundry app.
    static let textSizeKey = PDFAnnotationKey(rawValue: "/PDFoundryTextSize")
    static let textColorKey = PDFAnnotationKey(rawValue: "/PDFoundryTextColor")

    /// On text markup that is one mark for all of its lines (see `otherLines`).
    static let wholeKey = PDFAnnotationKey(rawValue: "/PDFoundryWhole")

    /// Text markup belongs to its text: it can be deleted, not moved.
    static let textMarkup: Set<String> = ["Highlight", "Underline", "StrikeOut"]
    /// The kinds of mark the reader can select and delete, whoever made them.
    static let markKinds: Set<String> = textMarkup.union(["Ink", "Stamp", "FreeText", "Square", "Circle", "Line", "Text"])

    static func tag(_ annotation: PDFAnnotation) {
        annotation.setValue(true, forAnnotationKey: tagKey)
        annotation.setValue(namePrefix + UUID().uuidString, forAnnotationKey: .name)
    }

    /// What marks a drawn annotation as PDFoundry's, for a copy of it.
    static func carryKeys(from original: PDFAnnotation, to copy: PDFAnnotation) {
        for key in [tagKey, pageStampKey, textSizeKey, textColorKey, .name, .flags, .contents] {
            if let value = original.value(forAnnotationKey: key) { copy.setValue(value, forAnnotationKey: key) }
        }
    }

    static func isOurs(_ annotation: PDFAnnotation) -> Bool {
        if flag(annotation.value(forAnnotationKey: tagKey)) { return true }
        return (annotation.value(forAnnotationKey: .name) as? String)?.hasPrefix(namePrefix) ?? false
    }

    static func isPageStamp(_ annotation: PDFAnnotation) -> Bool {
        flag(annotation.value(forAnnotationKey: pageStampKey))
    }

    static func isDeletable(_ annotation: PDFAnnotation) -> Bool {
        markKinds.contains(annotation.type ?? "") && !isPageStamp(annotation)
    }

    static func isMovable(_ annotation: PDFAnnotation) -> Bool {
        isOurs(annotation) && isDeletable(annotation) && !textMarkup.contains(annotation.type ?? "")
    }

    /// Stamps keep their shape when resized from a corner; shapes stretch freely.
    static func keepsProportion(_ annotation: PDFAnnotation) -> Bool {
        ["Stamp", "FreeText", "Ink", "Text"].contains(annotation.type ?? "")
    }

    static func textSize(of annotation: PDFAnnotation) -> CGFloat? {
        (annotation.value(forAnnotationKey: textSizeKey) as? NSNumber).map { CGFloat(truncating: $0) }.flatMap { $0 > 0 ? $0 : nil }
    }

    static func setTextSize(_ size: CGFloat, of annotation: PDFAnnotation) {
        annotation.setValue(NSNumber(value: Double(size)), forAnnotationKey: textSizeKey)
        // What other apps set the text in when it is edited there. Only for text that draws itself: PDFKit would draw text
        // read from a file anew, without its lines and colour.
        if annotation is TypedTextAnnotation { annotation.font = PlatformFont(name: PageStamps.font, size: size) }
    }

    /// The boxes of the lines text markup covers, in page space: one mark can cover several lines.
    static func lines(of annotation: PDFAnnotation) -> [CGRect] {
        let points = (annotation.quadrilateralPoints ?? []).map(\.cgPointValue)
        guard textMarkup.contains(annotation.type ?? ""), points.count >= 4 else { return [annotation.bounds] }
        return stride(from: 0, to: points.count - 3, by: 4).map { start in
            let corners = points[start..<start + 4]
            let xs = corners.map(\.x), ys = corners.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                .offsetBy(dx: annotation.bounds.minX, dy: annotation.bounds.minY)
        }
    }

    /// One mark over all of `lines` (page space).
    static func markup(_ type: PDFAnnotationSubtype, over lines: [CGRect], color: PlatformColor) -> PDFAnnotation {
        let bounds = lines.dropFirst().reduce(lines[0]) { $0.union($1) }
        let annotation = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
        annotation.color = color
        annotation.setValue(true, forAnnotationKey: wholeKey)
        annotation.quadrilateralPoints = lines.map { $0.offsetBy(dx: -bounds.minX, dy: -bounds.minY) }.flatMap { line in
            [CGPoint(x: line.minX, y: line.maxY), CGPoint(x: line.maxX, y: line.maxY), CGPoint(x: line.minX, y: line.minY), CGPoint(x: line.maxX, y: line.minY)]
        }.map(NSValue.init(cgPoint:))
        return annotation
    }

    /// The rest of a highlight over several lines from an older version, which made one mark for each line. They were made
    /// in the same moment, which the file still says.
    static func otherLines(of mark: PDFAnnotation, on page: PDFPage) -> [PDFAnnotation] {
        func isOneLine(_ annotation: PDFAnnotation) -> Bool {
            textMarkup.contains(annotation.type ?? "") && isOurs(annotation) && !flag(annotation.value(forAnnotationKey: wholeKey))
        }
        guard isOneLine(mark), let made = mark.modificationDate else { return [] }
        return page.annotations.filter { other in
            // A second apart: the clock may have moved on between two lines.
            other !== mark && isOneLine(other) && other.type == mark.type && other.color == mark.color
                && other.modificationDate.map { abs($0.timeIntervalSince(made)) <= 1 } ?? false
        }
    }

    /// The topmost mark at `point` (page space) that the reader can select. Page stamps, links, form fields and
    /// pop-ups are passed over, so a mark under a watermark can still be picked.
    static func mark(at point: CGPoint, on page: PDFPage) -> PDFAnnotation? {
        page.annotations.reversed().first { annotation in
            guard isDeletable(annotation) else { return false }
            // Thin marks (an underline, a line) get a slightly larger target.
            return lines(of: annotation).contains { $0.insetBy(dx: -6, dy: -6).contains(point) }
        }
    }

    /// The movable mark nearest to `point`, no more than `distance` away: a check in its box is much smaller than a finger.
    static func smallMark(near point: CGPoint, on page: PDFPage, within distance: CGFloat) -> PDFAnnotation? {
        page.annotations.filter(isMovable).map { mark in
            let box = mark.bounds
            return (mark, hypot(max(box.minX - point.x, 0, point.x - box.maxX), max(box.minY - point.y, 0, point.y - box.maxY)))
        }.filter { $0.1 <= distance }.min { $0.1 < $1.1 }?.0
    }

    private static func flag(_ value: Any?) -> Bool {
        switch value {
        case let bool as Bool: bool
        case let number as NSNumber: number.boolValue
        case let string as String: string == "true" || string == "/true"
        default: false
        }
    }
}

/// What a move or resize changes on a mark, kept so Undo can put it back exactly.
struct AnnotationGeometry: Equatable {
    var bounds: CGRect
    var start: CGPoint?
    var end: CGPoint?
    var textSize: CGFloat?

    init(_ annotation: PDFAnnotation) {
        bounds = annotation.bounds
        if annotation.type == "Line" {
            start = annotation.startPoint
            end = annotation.endPoint
        }
        textSize = Annotations.textSize(of: annotation)
    }

    /// Puts these values on `annotation`.
    func apply(to annotation: PDFAnnotation) {
        annotation.bounds = bounds
        if let start, let end {
            annotation.startPoint = start
            annotation.endPoint = end
        }
        if let textSize { Annotations.setTextSize(textSize, of: annotation) }
    }

    /// The same mark fitted into `target`: line ends and the size of typed text scale with the box.
    func moved(to target: CGRect) -> AnnotationGeometry {
        var result = self
        result.bounds = target
        let sx = bounds.width > 0 ? target.width / bounds.width : 1
        let sy = bounds.height > 0 ? target.height / bounds.height : 1
        // PDFKit keeps line ends relative to the annotation's origin.
        if let start { result.start = CGPoint(x: start.x * sx, y: start.y * sy) }
        if let end { result.end = CGPoint(x: end.x * sx, y: end.y * sy) }
        // The box may lie on its side on a turned page: the smaller factor holds either way. Moving changes nothing.
        if let textSize, abs(min(sx, sy) - 1) > 0.001 { result.textSize = (textSize * min(sx, sy) * 10).rounded() / 10 }
        return result
    }
}

/// Annotations made here with a `draw` of their own. The file gets their drawing; one read from a file is PDFKit's own.
nonisolated protocol DrawsItself {}

/// Draws pages to images: as the reader sees them (crop box and rotation), with their annotations, on white.
nonisolated enum PageImage {
    /// The most pixels a picture of a page may have (about 145 MB in memory). An A3 page fits at 300 dpi; a larger
    /// one, such as a poster, gets a lower resolution instead of running the app out of memory.
    static let maximumPixels: CGFloat = 36_000_000

    /// `dpi`, or less when a page of `size` points would have more than `maximumPixels` at it.
    static func dpi(_ dpi: CGFloat, for size: CGSize, maximumPixels: CGFloat = maximumPixels) -> CGFloat {
        let full = (size.width * dpi / 72) * (size.height * dpi / 72)
        guard full > maximumPixels, full > 0 else { return dpi }
        return max(1, (dpi * (maximumPixels / full).squareRoot()).rounded(.down))
    }

    /// The page as shown, `dpi` pixels per inch (less for a very large page, see `maximumPixels`).
    static func image(of page: PDFPage, dpi wanted: CGFloat, box: PDFDisplayBox = .cropBox) -> CGImage? {
        let size = displayedSize(of: page, box: box)
        let dpi = Self.dpi(wanted, for: size)
        let scale = dpi / 72
        let width = max(1, Int((size.width * scale).rounded())), height = max(1, Int((size.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(PlatformColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        draw(page, box: box, to: context)
        return context.makeImage()
    }

    /// Draws the page as shown, with `box`'s lower-left corner at the origin.
    ///
    /// PDFPage.draw applies the rotation and the box's origin itself, except to marks that draw themselves: until they are
    /// read from a file again, they would come out turned and in the wrong place on a page that is turned or whose box
    /// doesn't start at 0,0.
    static func draw(_ page: PDFPage, box: PDFDisplayBox, to context: CGContext) {
        let bounds = page.bounds(for: box)
        let own = page.rotation % 360 == 0 && bounds.origin == .zero ? [] : page.annotations.filter { $0 is DrawsItself && $0.shouldDisplay }
        for mark in own { mark.shouldDisplay = false }
        context.saveGState()
        page.draw(with: box, to: context)
        context.restoreGState()
        for mark in own { mark.shouldDisplay = true }
        guard !own.isEmpty else { return }
        let transform = page.transform(for: box), shown = bounds.applying(transform)
        context.saveGState()
        context.concatenate(transform.concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY)))
        context.clip(to: bounds)
        for mark in own { mark.draw(with: box, in: context) }
        context.restoreGState()
    }

    /// The size of `box` as shown, with the page's rotation applied.
    static func displayedSize(of page: PDFPage, box: PDFDisplayBox = .cropBox) -> CGSize {
        let bounds = page.bounds(for: box)
        let turned = ((page.rotation % 360) + 360) % 360
        return turned == 90 || turned == 270 ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
    }
}
