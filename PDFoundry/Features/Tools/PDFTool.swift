import SwiftUI

/// A tool on the Tools tab: something done to whole files.
enum PDFTool: CaseIterable, Identifiable {
    case scan, photos, exportImages, merge, extract, split, protect, compress, redact, makeSearchable, pageNumbers, watermark

    var id: Self { self }

    var title: String {
        switch self {
        case .scan: "Scan Document"
        case .photos: "Create from Photos"
        case .exportImages: "Export as Images"
        case .merge: "Merge PDFs"
        case .extract: "Extract Pages"
        case .split: "Split PDF"
        case .protect: "Password-protect"
        case .compress: "Compress"
        case .redact: "Redact"
        case .makeSearchable: "Make Searchable"
        case .pageNumbers: "Page Numbers"
        case .watermark: "Watermark"
        }
    }

    var detail: String {
        switch self {
        case .scan: "Turn paper into a PDF"
        case .photos: "Make a PDF from pictures"
        case .exportImages: "Save pages as pictures"
        case .merge: "Join documents into one"
        case .extract: "Save pages as a new PDF"
        case .split: "Make several PDFs from one"
        case .protect: "Lock a PDF with a password"
        case .compress: "Make a PDF smaller"
        case .redact: "Black out text for good"
        case .makeSearchable: "Find text in scanned pages"
        case .pageNumbers: "Number every page"
        case .watermark: "Stamp text across pages"
        }
    }

    var symbol: String {
        switch self {
        case .scan: "document.viewfinder"
        case .photos: "photo.on.rectangle"
        case .exportImages: "photo.stack"
        case .merge: "arrow.triangle.merge"
        case .extract: "arrow.up.doc"
        case .split: "scissors"
        case .protect: "lock.doc"
        case .compress: "arrow.down.right.and.arrow.up.left"
        case .redact: "rectangle.dashed.badge.record"
        case .makeSearchable: "text.viewfinder"
        case .pageNumbers: "number"
        case .watermark: "seal"
        }
    }

    var section: ToolSection {
        switch self {
        case .scan, .photos, .exportImages: .create
        case .merge, .extract, .split: .combine
        case .protect, .compress, .redact: .protect
        case .makeSearchable, .pageNumbers, .watermark: .enhance
        }
    }

    /// Tools that change a document open it in the reader, with the tool on top, so the change is an ordinary
    /// edit (Undo, Revert, saved straight away, the password kept).
    var readerTool: ReaderTool? {
        switch self {
        case .redact: .redact
        case .makeSearchable: .makeSearchable
        case .pageNumbers: .pageNumbers
        case .watermark: .watermark
        default: nil
        }
    }
}

/// A tool the reader opens on top of a document: from the Tools tab or the reader's More menu.
enum ReaderTool: Identifiable, Hashable {
    case redact, makeSearchable, pageNumbers, watermark

    var id: Self { self }
}

/// The groups on the Tools tab. A group without tools yet is not shown.
enum ToolSection: CaseIterable, Identifiable {
    case create, combine, protect, enhance

    var id: Self { self }

    var title: String {
        switch self {
        case .create: "Create"
        case .combine: "Combine & split"
        case .protect: "Protect & optimize"
        case .enhance: "Enhance"
        }
    }

    /// The tile colour for the group's tools, from the brand palette.
    var tint: Color {
        switch self {
        case .create: Brand.ember
        case .combine: Brand.steel
        case .protect: Brand.graphite
        case .enhance: Brand.emberDeep
        }
    }

    /// The tools in this group. Scan is left out where the device can't scan documents.
    func tools(scanAvailable: Bool) -> [PDFTool] {
        PDFTool.allCases.filter { $0.section == self && ($0 != .scan || scanAvailable) }
    }

    static func shown(scanAvailable: Bool) -> [ToolSection] {
        allCases.filter { !$0.tools(scanAvailable: scanAvailable).isEmpty }
    }
}
