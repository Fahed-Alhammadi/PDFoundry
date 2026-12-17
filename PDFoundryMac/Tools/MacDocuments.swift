import AppKit
import PDFKit

/// New documents made by the tools. A tool that makes one new PDF (Merge, Extract, Create from Images, Compress,
/// Scan) opens it as a new untitled window, the Apple way: nothing is written until the user saves it, and the
/// source file is never written.
enum MacDocuments {
    /// Opens `document` in a new window titled `name`, unsaved and marked edited: closing it asks to save, and ⌘S
    /// asks where to put it (the name is suggested). `display: false` (tests) adds it without a window.
    @discardableResult
    static func openUntitled(_ document: PDFDocument, name: String, display: Bool = true) throws -> PDFoundryDocument {
        add(try PDFoundryDocument(untitled: document, name: name), display: display)
    }

    /// The same from a PDF's bytes. A protected PDF opens with `password` without asking, and keeps it.
    @discardableResult
    static func openUntitled(_ data: Data, name: String, password: String?, display: Bool = true) throws -> PDFoundryDocument {
        add(try PDFoundryDocument(untitled: data, name: name, password: password), display: display)
    }

    private static func add(_ opened: PDFoundryDocument, display: Bool) -> PDFoundryDocument {
        NSDocumentController.shared.addDocument(opened)
        if display {
            opened.makeWindowControllers()
            opened.showWindows()
        }
        return opened
    }
}
