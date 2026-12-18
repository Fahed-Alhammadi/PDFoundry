import PDFKit

/// The order Tab moves through a form: the text fields that can be typed in, page by page, top to bottom and then
/// left to right (fields whose tops are within a few points of a row's first field count as that row). Checkboxes,
/// radio buttons, lists and signature fields are left out: reaching them would mean clicking them, which changes them.
enum FormTabbing {
    /// How far below a row's top field another field may start and still be in that row, in PDF points.
    static let rowTolerance: CGFloat = 4

    static func fields(in document: PDFDocument) -> [(page: PDFPage, widget: PDFAnnotation)] {
        (0..<document.pageCount).flatMap { index -> [(page: PDFPage, widget: PDFAnnotation)] in
            guard let page = document.page(at: index) else { return [] }
            let widgets = page.annotations
                .filter { $0.type == "Widget" && $0.widgetFieldType == .text && !$0.isReadOnly && $0.shouldDisplay }
            return order(widgets.map(\.bounds)).map { (page, widgets[$0]) }
        }
    }

    /// The reading order of boxes on one page (PDF coordinates, y up), as positions in `boxes`. Rows are made first,
    /// each measured from its own top field, so the order is the same however the boxes are given; comparing fields
    /// two by two instead is not consistent when fields are staggered, and Tab then jumps around.
    static func order(_ boxes: [CGRect]) -> [Int] {
        let topDown = boxes.indices.sorted { a, b in
            boxes[a].maxY != boxes[b].maxY ? boxes[a].maxY > boxes[b].maxY : boxes[a].minX < boxes[b].minX
        }
        var rows: [[Int]] = []
        var rowTop = CGFloat.infinity
        for index in topDown {
            if rows.isEmpty || rowTop - boxes[index].maxY > rowTolerance {
                rows.append([index])
                rowTop = boxes[index].maxY
            } else {
                rows[rows.count - 1].append(index)
            }
        }
        return rows.flatMap { row in
            row.sorted { a, b in
                boxes[a].minX != boxes[b].minX ? boxes[a].minX < boxes[b].minX : boxes[a].maxY > boxes[b].maxY
            }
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
