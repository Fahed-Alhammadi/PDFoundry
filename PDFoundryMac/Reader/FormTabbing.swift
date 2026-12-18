import PDFKit

/// The order Tab moves through a form: the text fields that can be typed in, page by page, top to bottom and then
/// left to right (fields whose tops are within a few points count as one row). Checkboxes, radio buttons, lists and
/// signature fields are left out: reaching them would mean clicking them, which changes them.
enum FormTabbing {
    static func fields(in document: PDFDocument) -> [(page: PDFPage, widget: PDFAnnotation)] {
        (0..<document.pageCount).flatMap { index -> [(page: PDFPage, widget: PDFAnnotation)] in
            guard let page = document.page(at: index) else { return [] }
            return page.annotations
                .filter { $0.type == "Widget" && $0.widgetFieldType == .text && !$0.isReadOnly && $0.shouldDisplay }
                .sorted { a, b in
                    abs(a.bounds.maxY - b.bounds.maxY) > 4 ? a.bounds.maxY > b.bounds.maxY : a.bounds.minX < b.bounds.minX
                }
                .map { (page, $0) }
        }
    }

    /// The field after `widget` (or before it, with Shift-Tab), going round at the ends. Nil when the form has no
    /// other text field.
    static func next(after widget: PDFAnnotation, in document: PDFDocument, backwards: Bool) -> (page: PDFPage, widget: PDFAnnotation)? {
        let order = fields(in: document)
        guard let index = order.firstIndex(where: { $0.widget === widget }), order.count > 1 else { return nil }
        let next = (index + (backwards ? order.count - 1 : 1)) % order.count
        return order[next]
    }
}
