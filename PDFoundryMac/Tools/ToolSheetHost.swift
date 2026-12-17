import AppKit
import PDFKit
import SwiftUI

/// Shows a tool's SwiftUI sheet as a sheet on a window (a document window or the start window), or as a window of
/// its own when there is none. The view closes it with the `close` it is given.
enum ToolSheetHost {
    /// Sheets on screen, kept until they close.
    private static var open: Set<NSWindow> = []

    /// `document`: the one the tool runs on (in-place tools), as `MacTools.present` was given it.
    static func present(_ sheet: ToolSheet, for document: PDFoundryDocument?, on parent: NSWindow?) {
        present(on: parent) { close in
            content(for: sheet, document: document, close: close)
        }
    }

    @ViewBuilder
    private static func content(for sheet: ToolSheet, document: PDFoundryDocument?, close: @escaping () -> Void) -> some View {
        switch sheet {
        case .merge(let inputs): MergeSheet(inputs: inputs, close: close)
        case .extract(let input): ExtractSheet(input: input, close: close)
        case .split(let input): SplitSheet(input: input, close: close)
        case .compress(let input): CompressSheet(input: input, close: close)
        case .exportImages(let input): ExportImagesSheet(input: input, close: close)
        case .makeSearchable:
            if let document { MakeSearchableSheet(document: document, close: close) }
        case .pageNumbers:
            if let model = document?.model { PageNumbersSheet(model: model, close: close) }
        case .watermark:
            if let model = document?.model { WatermarkSheet(model: model, close: close) }
        }
    }

    static func present<Content: View>(on parent: NSWindow?, _ content: (_ close: @escaping () -> Void) -> Content) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300), styleMask: [.titled, .closable],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let close: () -> Void = { [weak window] in
            guard let window else { return }
            if let parent = window.sheetParent {
                parent.endSheet(window)
            } else {
                window.close()
            }
            open.remove(window)
        }
        let host = NSHostingController(rootView: content(close))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        open.insert(window)
        if let parent {
            parent.beginSheet(window) { _ in open.remove(window) }
        } else {
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
    }
}

/// A small picture of a page, drawn once (cropped and turned as shown).
struct PageThumbnail: View {
    let page: PDFPage?
    var height: CGFloat = 120

    @State private var image: NSImage?

    var body: some View {
        let size = page.map { PageImage.displayedSize(of: $0) } ?? CGSize(width: 612, height: 792)
        Group {
            if let image {
                Image(nsImage: image).resizable()
            } else {
                Color.white
            }
        }
        .aspectRatio(size.width / max(size.height, 1), contentMode: .fit)
        .frame(height: height)
        .clipShape(.rect(cornerRadius: 3))
        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
        .task(id: page.map(ObjectIdentifier.init)) {
            guard let page, let rendered = PageImage.image(of: page, dpi: 36 * height / 120) else { return }
            image = NSImage(cgImage: rendered, size: .zero)
        }
        .accessibilityHidden(true)
    }
}

/// The header of a tool sheet: the title and a line under it.
struct ToolSheetHeader: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(detail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// How a protected input is described: "“Name” · 3 pages".
extension ToolInput {
    var summary: String {
        "“\(name)” · \(pageCount == 1 ? "1 page" : "\(pageCount) pages")"
    }
}
