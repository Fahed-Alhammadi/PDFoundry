import PDFKit

/// What Document Info shows: facts about the file (read-only) and the four entries the user can edit.
struct DocumentInfo {
    /// Title, Author, Subject and Keywords as text. Keywords are one comma-separated line.
    struct Editable: Equatable {
        var title = ""
        var author = ""
        var subject = ""
        var keywords = ""

        init(title: String = "", author: String = "", subject: String = "", keywords: String = "") {
            self.title = title
            self.author = author
            self.subject = subject
            self.keywords = keywords
        }

        init(_ attributes: [AnyHashable: Any]) {
            title = DocumentInfo.text(attributes[PDFDocumentAttribute.titleAttribute])
            author = DocumentInfo.text(attributes[PDFDocumentAttribute.authorAttribute])
            subject = DocumentInfo.text(attributes[PDFDocumentAttribute.subjectAttribute])
            keywords = DocumentInfo.text(attributes[PDFDocumentAttribute.keywordsAttribute])
        }
    }

    var fileName: String
    /// "PDFoundry" for documents kept in the app, otherwise where the file lives ("iCloud Drive › Contracts").
    var location: String
    var fileSize: Int
    var pageCount: Int
    /// The first page's size as shown (crop box, rotation applied), in points.
    var pageSize: CGSize?
    var created: Date?
    var modified: Date?
    var producer: String?
    var creator: String?
    var editable: Editable

    var title: String { editable.title }
    var author: String { editable.author }
    var subject: String { editable.subject }
    var keywords: String { editable.keywords }

    init(url: URL, document: PDFDocument?, savedSize: Int?) {
        let attributes = document?.documentAttributes ?? [:]
        fileName = url.lastPathComponent
        #if os(iOS)
        location = PDFOperations.isInsideFolder(url, URL.documentsDirectory) ? "PDFoundry" : DocumentStore.location(of: url)
        #else
        // The Mac has no library: the folder the file is in, as Finder names it.
        location = FileManager.default.displayName(atPath: url.deletingLastPathComponent().path(percentEncoded: false))
        #endif
        fileSize = savedSize ?? 0
        pageCount = document?.pageCount ?? 0
        if let page = document?.page(at: 0) {
            let box = page.bounds(for: .cropBox)
            pageSize = page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        }
        created = attributes[PDFDocumentAttribute.creationDateAttribute] as? Date
        modified = attributes[PDFDocumentAttribute.modificationDateAttribute] as? Date
        producer = Self.optionalText(attributes[PDFDocumentAttribute.producerAttribute])
        creator = Self.optionalText(attributes[PDFDocumentAttribute.creatorAttribute])
        editable = Editable(attributes)
    }

    /// `attributes` with the four editable entries replaced. Empty entries are removed; the rest is untouched.
    static func attributes(_ attributes: [AnyHashable: Any], setting editable: Editable) -> [AnyHashable: Any] {
        var result = attributes
        func set(_ key: PDFDocumentAttribute, _ value: Any?) {
            if let value { result[key] = value } else { result.removeValue(forKey: key) }
        }
        func clean(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        set(.titleAttribute, clean(editable.title))
        set(.authorAttribute, clean(editable.author))
        set(.subjectAttribute, clean(editable.subject))
        let keywords = editable.keywords.split(separator: ",").compactMap { clean(String($0)) }
        set(.keywordsAttribute, keywords.isEmpty ? nil : keywords)
        return result
    }

    private static func text(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if let list = value as? [Any] { return list.compactMap { $0 as? String }.joined(separator: ", ") }
        return ""
    }

    private static func optionalText(_ value: Any?) -> String? {
        let string = text(value).trimmingCharacters(in: .whitespacesAndNewlines)
        return string.isEmpty ? nil : string
    }
}

/// Turns a crop rectangle drawn on the page as it is shown into the page's own crop box, and back.
///
/// The display rectangle is a fraction of the whole page (its media box) as shown: origin at the top left, `/Rotate`
/// applied. The page rectangle is in the page's unrotated coordinates (origin bottom left), clamped to the media box.
nonisolated enum CropMath {
    static func pageRect(fromDisplay display: CGRect, mediaBox media: CGRect, rotation: Int) -> CGRect {
        let unit = display.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !unit.isNull else { return .zero }
        let a = point(u: unit.minX, v: unit.minY, media: media, rotation: rotation)
        let b = point(u: unit.maxX, v: unit.maxY, media: media, rotation: rotation)
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        return rect.intersection(media)
    }

    static func displayRect(fromPage page: CGRect, mediaBox media: CGRect, rotation: Int) -> CGRect {
        let box = page.standardized.intersection(media)
        guard !box.isNull, media.width > 0, media.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let a = unit(box.origin, media: media, rotation: rotation)
        let b = unit(CGPoint(x: box.maxX, y: box.maxY), media: media, rotation: rotation)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private static func normalized(_ rotation: Int) -> Int { ((rotation % 360) + 360) % 360 }

    /// A point given as fractions of the shown page (u across, v down) in page coordinates.
    private static func point(u: CGFloat, v: CGFloat, media m: CGRect, rotation: Int) -> CGPoint {
        switch normalized(rotation) {
        case 90: CGPoint(x: m.minX + v * m.width, y: m.minY + u * m.height)
        case 180: CGPoint(x: m.maxX - u * m.width, y: m.minY + v * m.height)
        case 270: CGPoint(x: m.maxX - v * m.width, y: m.maxY - u * m.height)
        default: CGPoint(x: m.minX + u * m.width, y: m.maxY - v * m.height)
        }
    }

    /// The inverse of `point`.
    private static func unit(_ p: CGPoint, media m: CGRect, rotation: Int) -> CGPoint {
        let x = (p.x - m.minX) / m.width, y = (p.y - m.minY) / m.height
        switch normalized(rotation) {
        case 90: return CGPoint(x: y, y: x)
        case 180: return CGPoint(x: 1 - x, y: y)
        case 270: return CGPoint(x: 1 - y, y: 1 - x)
        default: return CGPoint(x: x, y: 1 - y)
        }
    }
}
