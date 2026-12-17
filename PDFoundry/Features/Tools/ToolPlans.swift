import CoreGraphics
import Foundation

// The choices of Split PDF and Export as Images, shared by the iPhone/iPad sheets and the Mac's. Moved here
// unchanged from `SplitView.swift` and `ExportImagesView.swift`.

/// How Split PDF divides a document, and whether the choice can be used.
struct SplitPlan {
    enum Mode: Hashable, CaseIterable {
        case everyPage, everyN, custom

        var title: String {
            switch self {
            case .everyPage: "Every page"
            case .everyN: "Every N pages"
            case .custom: "Custom ranges"
            }
        }
    }

    let pageCount: Int
    var mode = Mode.everyN
    var n = 2
    var ranges = ""

    var parts: Result<[[Int]], RangeError> {
        switch mode {
        case .everyPage: .success(PageRanges.every(1, pageCount: pageCount))
        case .everyN: .success(PageRanges.every(n, pageCount: pageCount))
        case .custom: PageRanges.parse(ranges, pageCount: pageCount)
        }
    }

    var error: String? {
        if case .failure(let error) = parts { return error.localizedDescription }
        return nil
    }

    var canSplit: Bool {
        if case .success(let parts) = parts { return !parts.isEmpty }
        return false
    }

    /// "Makes 3 files.", or nil while the ranges can't be used.
    var summary: String? {
        guard case .success(let parts) = parts, !parts.isEmpty else { return nil }
        return parts.count == 1 ? "Makes 1 file." : "Makes \(parts.count) files."
    }
}

/// What Export as Images makes: which pages, the format and the resolution.
struct ExportPlan {
    enum Pages: Hashable { case all, custom }

    let pageCount: Int
    var pages = Pages.all
    var ranges = ""
    var png = true
    var print = false

    var dpi: CGFloat { print ? ExportImages.printDPI : ExportImages.screenDPI }

    /// The chosen pages (zero-based, in order, each once), or why the ranges can't be used.
    var chosen: Result<[Int], RangeError> {
        switch pages {
        case .all: return .success(Array(0..<pageCount))
        case .custom:
            return PageRanges.parse(ranges, pageCount: pageCount).map { parts in
                var seen = Set<Int>()
                return parts.flatMap { $0 }.filter { seen.insert($0).inserted }
            }
        }
    }

    var error: String? {
        if case .failure(let error) = chosen { return error.localizedDescription }
        return nil
    }

    var summary: String? {
        guard case .success(let pages) = chosen, !pages.isEmpty else { return nil }
        return pages.count == 1 ? "Makes 1 picture." : "Makes \(pages.count) pictures."
    }
}
