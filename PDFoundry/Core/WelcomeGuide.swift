import PDFKit
import UIKit

/// The guide placed in the library on first launch. It says where each feature is, and every feature can be tried on
/// it: text to mark up and redact, a form to fill in and sign, a scanned page to make searchable, and a table of
/// contents. The names in it are the names on the buttons: change them together.
enum WelcomeGuide {
    static let chapters = ["What PDFoundry does", "Try Markup", "Try Fill & Sign", "Try Make Searchable"]
    /// A word that is only on the scanned page.
    static let scannedWord = "lighthouse"

    private static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let ink = UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1)
    private static let fieldColor = UIColor(red: 0.93, green: 0.95, blue: 0.99, alpha: 1)
    private static let ember = UIColor(red: 0.886, green: 0.318, blue: 0.106, alpha: 1)

    static func data() throws -> Data {
        let drawn = UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            context.beginPage()
            overview()
            context.beginPage()
            markup()
            context.beginPage()
            form()
            context.beginPage()
            scan()
        }
        // The fields and the table of contents are added to a document PDFKit built, so they are written with it.
        guard let source = PDFDocument(data: drawn) else { throw PDFoundryError.nothingToSave }
        let document = PDFDocument()
        for index in 0..<source.pageCount {
            guard let page = source.page(at: index) else { continue }
            document.insert(page, at: document.pageCount)
        }
        document.documentAttributes = [PDFDocumentAttribute.titleAttribute: "Welcome to PDFoundry",
                                       PDFDocumentAttribute.subjectAttribute: "A short guide to try things on"]
        if let page = document.page(at: 2) { (fields + links(to: document.page(at: 0))).forEach(page.addAnnotation) }
        document.outlineRoot = outline(of: document)
        guard let data = document.dataRepresentation() else { throw PDFoundryError.nothingToSave }
        return data
    }

    // MARK: Pages

    private static func overview() {
        ink.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: 612, height: 170))
        ember.setFill()
        UIRectFill(CGRect(x: 0, y: 170, width: 612, height: 6))
        draw("Welcome to PDFoundry", size: 38, weight: .bold, color: .white, y: 58, height: 50)
        draw("Read, merge, edit and sign PDF documents.", size: 17, color: UIColor(white: 1, alpha: 0.8), y: 112, height: 30)

        let sections: [(String, String)] = [
            ("Open", "In Documents, tap + for Open from Files, Scan Document or Create from Photos. Tap … on a document to pin, rename, duplicate, share or delete it."),
            ("Read", "Tap the magnifying glass to search, or the page counter to go to a page. The … menu has Contents, Document Info, Make Searchable, Page Numbers, Watermark, Protect with Password and Revert to Original."),
            ("Markup", "Highlight, underline or strike through text, type, draw, add shapes and comments, or redact."),
            ("Fill & Sign", "Add a signature, initials, text, the date, a check or a cross. Tap a form field to fill it in."),
            ("Pages", "Reorder, rotate, crop, move, duplicate, extract, add or delete pages."),
            ("Tools", "Merge, split, protect or compress PDFs, save pages as pictures, and more."),
            ("Private", "Everything stays on this device. PDFoundry has no account, no ads and no tracking."),
        ]
        var y: CGFloat = 204
        for (title, body) in sections {
            draw(title, size: 18, weight: .semibold, color: ember, y: y, height: 24)
            // Each paragraph takes the height it needs, so none is cut.
            let height = draw(body, size: 13.5, y: y + 25, height: 120)
            y += 25 + height + 14
        }
    }

    private static func markup() {
        heading("Try Markup")
        let steps = [
            "Tap Markup, then Highlight, choose a color and drag over this sentence.",
            "Tap Text to type a note (tap it later to edit it), or Draw to write with your finger or Apple Pencil.",
            "Tap Shapes and draw a rectangle here. Tap it afterwards to move, resize or delete it.",
            "Tap Comment, then tap the page to leave a note.",
        ]
        var y: CGFloat = 140
        for step in steps {
            draw(step, size: 16, y: y, height: 50)
            y += 64
        }
        draw("Redact removes text for good. Tap Redact, drag a box over the line below, then tap Apply.", size: 16, y: 480, height: 50)
        UIColor(white: 0.95, alpha: 1).setFill()
        UIRectFill(CGRect(x: 56, y: 546, width: 500, height: 40))
        draw("Made-up account number: 0000 1234 5678", size: 16, x: 70, y: 556, height: 24)
    }

    private static func form() {
        heading("Try Fill & Sign")
        draw("Tap a box to fill it in. Then tap Fill & Sign to add your signature and the date.", size: 16, y: 126, height: 50)
        draw("Full name", size: 12, color: .darkGray, y: 200, height: 18)
        draw("City", size: 12, color: .darkGray, y: 270, height: 18)
        draw("I have tried the form", size: 14, x: 86, y: 345, height: 22)
        line(x: 56, width: 280)
        draw("Signature", size: 12, color: .darkGray, y: 520, height: 18)
        line(x: 376, width: 180)
        // PDFKit draws nothing for an empty signature field.
        fieldColor.setFill()
        UIRectFill(CGRect(x: 56, y: signatureTop, width: 280, height: signatureHeight))
        draw("A signature field: tap it to sign.", size: 12, color: .darkGray, y: signatureTop - 20, height: 18)
        draw("Date", size: 12, color: .darkGray, x: 376, y: 520, height: 18)
        draw("Links", size: 18, weight: .semibold, color: ember, y: linksTop - 32, height: 24)
        for (index, title) in linkTitles.enumerated() {
            draw(title, size: 16, color: UIColor(red: 0.05, green: 0.2, blue: 0.62, alpha: 1), y: linksTop + CGFloat(index) * linkHeight, height: 24)
        }
    }

    private static let signatureTop: CGFloat = 420, signatureHeight: CGFloat = 90
    private static let linksTop: CGFloat = 620, linkHeight: CGFloat = 32
    private static let linkTitles = ["Go to the first page", "Open the PDFoundry website"]

    /// A picture of a page, as a scanner makes it: its words are not text until Make Searchable has read them.
    private static func scan() {
        let picture = ImageRenderer.image(size: page.size, scale: 2, opaque: true) { _ in
            UIColor(red: 0.97, green: 0.96, blue: 0.94, alpha: 1).setFill()
            UIRectFill(page)
            heading("Try Make Searchable")
            draw("This page is a picture, like a page from a scanner. The file has no text for it, so other apps can't search it.", size: 18, y: 150, height: 60)
            draw("Tap the … menu, then Make Searchable, then Start.", size: 18, y: 240, height: 60)
            draw("Afterwards the words are in the file. Search for \(scannedWord): it is only on this page.", size: 18, y: 310, height: 60)
        }
        // As a JPEG the picture stays small in the file.
        (picture.jpegData(compressionQuality: 0.7).flatMap(UIImage.init(data:)) ?? picture).draw(in: page)
    }

    // MARK: Fields and contents

    private static var fields: [PDFAnnotation] {
        // Page space has its origin at the bottom left.
        func field(_ name: String, _ type: PDFAnnotationWidgetSubtype, x: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat) -> PDFAnnotation {
            let bounds = CGRect(x: x, y: page.height - top - height, width: width, height: height)
            let annotation = PDFAnnotation(bounds: bounds, forType: .widget, withProperties: nil)
            annotation.widgetFieldType = type
            annotation.fieldName = name
            annotation.backgroundColor = fieldColor
            let border = PDFBorder()
            border.lineWidth = 1
            annotation.border = border
            annotation.color = .gray
            return annotation
        }
        let name = field("Full name", .text, x: 56, top: 220, width: 500, height: 30)
        let city = field("City", .text, x: 56, top: 290, width: 500, height: 30)
        for text in [name, city] {
            text.font = UIFont(name: "Helvetica", size: 14)
            text.fontColor = .black
            text.widgetStringValue = ""
        }
        let tried = field("I have tried the form", .button, x: 56, top: 344, width: 20, height: 20)
        tried.widgetControlType = .checkBoxControl
        tried.buttonWidgetStateString = "Yes"
        tried.buttonWidgetState = .offState
        let signature = field("Signature", .signature, x: 56, top: signatureTop, width: 280, height: signatureHeight)
        return [name, city, tried, signature]
    }

    /// One link to a page of the guide, one to the web.
    private static func links(to first: PDFPage?) -> [PDFAnnotation] {
        linkTitles.indices.map { index in
            let bounds = CGRect(x: 56, y: page.height - linksTop - CGFloat(index) * linkHeight - 26, width: 260, height: linkHeight - 2)
            let link = PDFAnnotation(bounds: bounds, forType: .link, withProperties: nil)
            if index == 0, let first {
                link.action = PDFActionGoTo(destination: PDFDestination(page: first, at: CGPoint(x: 0, y: page.height)))
            } else {
                link.url = AppInfo.website
            }
            return link
        }
    }

    private static func outline(of document: PDFDocument) -> PDFOutline {
        let root = PDFOutline()
        for (index, chapter) in chapters.enumerated() {
            guard let page = document.page(at: index) else { continue }
            let entry = PDFOutline()
            entry.label = chapter
            entry.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: Self.page.height))
            root.insertChild(entry, at: root.numberOfChildren)
        }
        return root
    }

    // MARK: Drawing

    private static func heading(_ text: String) {
        draw(text, size: 30, weight: .bold, y: 72, height: 40)
    }

    private static func line(x: CGFloat, width: CGFloat) {
        UIColor(white: 0.55, alpha: 1).setFill()
        UIRectFill(CGRect(x: x, y: 512, width: width, height: 1))
    }

    /// Draws `text` and returns the height it took.
    @discardableResult
    private static func draw(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor = ink,
                             x: CGFloat = 56, y: CGFloat, height: CGFloat) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        let styled = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: size, weight: weight),
                                                                   .foregroundColor: color, .paragraphStyle: style])
        let box = CGRect(x: x, y: y, width: 556 - x, height: height)
        styled.draw(in: box)
        return ceil(styled.boundingRect(with: box.size, options: .usesLineFragmentOrigin, context: nil).height)
    }
}
