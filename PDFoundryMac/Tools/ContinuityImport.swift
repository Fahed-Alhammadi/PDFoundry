import AppKit
import PDFKit

/// File › Import from iPhone (Continuity Camera). AppKit fills that menu with the nearby iPhones and iPads and their
/// Take Photo / Scan Documents / Add Sketch items. It asks the responder chain for an object that takes images
/// (`validRequestor(forSendType:returnType:)`), and hands the result over on a pasteboard (`readSelection(from:)`).
/// The app delegate and each document window answer, so it works with or without a window open.
///
/// What comes back opens as a new untitled document, as the iPhone's Scan does into the library: a scan arrives as a
/// PDF, photos and sketches as images (one page each, through `PDFOperations.document(from:)`).
enum ContinuityImport {
    /// The pasteboard types the import takes.
    static let returnTypes: [NSPasteboard.PasteboardType] = [
        .pdf, .tiff, .png, NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic"),
    ]

    /// Whether a requestor takes this exchange: nothing is sent, and something the import reads comes back.
    static func accepts(sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Bool {
        guard sendType == nil, let returnType else { return false }
        return returnTypes.contains(returnType) || NSImage.imageTypes.contains(returnType.rawValue)
    }

    /// Opens what is on `pasteboard` as a new untitled document named "Scan <date>", as on the iPhone. Nil when the
    /// pasteboard holds neither a PDF nor an image. `display: false` (tests) opens it without a window.
    @discardableResult
    static func open(from pasteboard: NSPasteboard, display: Bool = true) throws -> PDFoundryDocument? {
        guard let document = try document(from: pasteboard) else { return nil }
        let name = "Scan \(Date.now.formatted(date: .abbreviated, time: .shortened))"
        return try MacDocuments.openUntitled(document, name: name, display: display)
    }

    private static func document(from pasteboard: NSPasteboard) throws -> PDFDocument? {
        if let data = pasteboard.data(forType: .pdf), let pdf = PDFDocument(data: data), pdf.pageCount > 0 {
            return pdf
        }
        let images = pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage] ?? []
        guard !images.isEmpty else { return nil }
        return try PDFOperations.document(from: images)
    }

    /// Reads the import and shows a problem in an alert. True when something was opened.
    static func read(from pasteboard: NSPasteboard) -> Bool {
        do {
            return try open(from: pasteboard) != nil
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }
}
