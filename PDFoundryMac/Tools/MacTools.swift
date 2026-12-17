import AppKit

/// The one entry point of the Tools menu (and File › New from Images…, File › Export as Images…). Each item carries
/// its `PDFTool`; the app delegate validates it with `isAvailable` and runs it with `run`.
///
/// Not built yet (Task 10): every tool is off, so its menu item is disabled. Password-protect and Remove Password
/// are not here: they work on the open document through `DocumentWindowController`.
enum MacTools {
    /// Whether `tool` can run now (with `document` in front, or none).
    static func isAvailable(_ tool: PDFTool, in document: PDFoundryDocument? = nil) -> Bool {
        false
    }

    /// Runs `tool`: on `document` when the tool changes a document, else on files the user picks.
    static func run(_ tool: PDFTool, from document: PDFoundryDocument?) {}
}
