import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The start window: recent and pinned files on the left, the Tools on the right. Shown at launch when no document
/// opens, when the Dock icon is clicked with no window open, and from Window › PDFoundry. A PDF dropped anywhere on
/// it opens. Opening a document from it closes it (Window › PDFoundry brings it back).
@MainActor
final class StartWindowController: NSWindowController, NSWindowDelegate {
    static let shared = StartWindowController()

    let model = StartModel()

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: true)
        window.title = AppInfo.name
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 420)
        window.tabbingMode = .disallowed
        // Window › PDFoundry already lists it.
        window.isExcludedFromWindowsMenu = true
        window.setFrameAutosaveName("PDFoundry start window")
        super.init(window: window)
        window.delegate = self
        let host = NSHostingController(rootView: StartView(model: model, openFromStart: { [weak self] url in
            self?.open(url)
        }))
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 860, height: 560))
        if window.frame.origin == .zero { window.center() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Shows the start window (lists refreshed) and returns it, for a tool's sheet.
    @discardableResult
    func showStart() -> NSWindow? {
        model.refresh()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        return window
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.refresh()
    }

    /// Opens a file from the list or a drop; the start window closes once it is open.
    func open(_ url: URL) {
        Task {
            if await model.open(url) { window?.close() }
        }
    }
}

/// What the start window shows, and what its rows do.
@MainActor
@Observable
final class StartModel {
    private(set) var recent: [URL] = []
    private(set) var pinned: [URL] = []

    let pins: PinStore
    /// The recent files; tests give their own.
    var recentURLs: () -> [URL] = { NSDocumentController.shared.recentDocumentURLs }
    /// Opens a file in a document window. True when it opened.
    var openDocument: (URL) async -> Bool = { url in
        do {
            _ = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
            return true
        } catch let error as CocoaError where error.code == .userCancelled {
            return false
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    /// Tells the user why something didn't work; tests record it.
    var report: (String) -> Void = { message in
        let alert = NSAlert()
        alert.messageText = "Couldn't Pin the File"
        alert.informativeText = message
        alert.runModal()
    }

    init(pins: PinStore = .shared) {
        self.pins = pins
    }

    func refresh() {
        pins.refresh()
        pinned = pins.pinned
        let pinnedPaths = Set(pinned.map(\.standardizedFileURL.path))
        // Pinned files are listed once, under Pinned.
        recent = recentURLs().filter { !pinnedPaths.contains($0.standardizedFileURL.path) }
    }

    func isPinned(_ url: URL) -> Bool { pins.isPinned(url) }

    func open(_ url: URL) async -> Bool {
        if isPinned(url) { pins.startAccess(url) }
        return await openDocument(url)
    }

    func togglePin(_ url: URL) {
        if pins.isPinned(url) {
            pins.unpin(url)
        } else {
            do {
                try pins.pin(url)
            } catch {
                report(error.localizedDescription)
            }
        }
        refresh()
    }

    /// Takes a file off Open Recent (the others stay, in the same order).
    func removeFromRecent(_ url: URL) {
        let controller = NSDocumentController.shared
        let kept = controller.recentDocumentURLs.filter { $0.standardizedFileURL != url.standardizedFileURL }
        controller.clearRecentDocuments(nil)
        for other in kept.reversed() { controller.noteNewRecentDocumentURL(other) }
        refresh()
    }

    func showInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Opens the PDFs dropped on the window. True when at least one was a PDF.
    func openDropped(_ urls: [URL], open: (URL) -> Void) -> Bool {
        let pdfs = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .pdf) == true }
        pdfs.forEach(open)
        return !pdfs.isEmpty
    }
}

/// The start window's contents.
struct StartView: View {
    let model: StartModel
    let openFromStart: (URL) -> Void

    @State private var dropping = false

    var body: some View {
        HStack(spacing: 0) {
            files
                .frame(width: 320)
            Divider()
            tools
        }
        .frame(minWidth: 640, minHeight: 420)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.openDropped(urls, open: openFromStart)
        } isTargeted: { dropping = $0 }
    }

    // MARK: Files

    private var files: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppInfo.name).font(.title2.weight(.semibold))
                    Text("Read, edit, fill in and sign PDFs").foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 36)
            .padding(.bottom, 12)
            List {
                if !model.pinned.isEmpty {
                    Section("Pinned") {
                        ForEach(model.pinned, id: \.self) { row($0, pinned: true) }
                    }
                }
                Section("Recent") {
                    if model.recent.isEmpty {
                        Text("Files you open appear here.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.recent, id: \.self) { row($0, pinned: false) }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            HStack {
                Button("Open…", systemImage: "folder") {
                    NSDocumentController.shared.openDocument(nil)
                }
                Spacer()
            }
            .padding(14)
        }
        .background(.background.secondary)
    }

    private func row(_ url: URL, pinned: Bool) -> some View {
        FileRow(url: url, pinned: pinned)
            .contentShape(.rect)
            .onTapGesture(count: 2) { openFromStart(url) }
            .contextMenu {
                Button("Open") { openFromStart(url) }
                Button("Show in Finder") { model.showInFinder(url) }
                Divider()
                Button(pinned ? "Unpin" : "Pin") { model.togglePin(url) }
                if !pinned {
                    Button("Remove from Recent") { model.removeFromRecent(url) }
                }
            }
            .accessibilityAction(named: "Open") { openFromStart(url) }
    }

    // MARK: Tools

    /// The Tools, in the catalog's groups and order. Scan is File › Import from iPhone on the Mac.
    private var tools: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Tools").font(.title2.weight(.semibold))
                ForEach(ToolSection.shown(scanAvailable: false)) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(section.title)
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12, alignment: .top)],
                                  spacing: 12) {
                            ForEach(section.tools(scanAvailable: false)) { tool in
                                Button { MacTools.run(tool, from: nil) } label: {
                                    ToolTile(tool: tool, tint: section.tint)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 36)
            .padding(.bottom, 22)
        }
    }
}

extension PDFTool {
    /// The tool's name on the Mac: there are no photos to pick, only images.
    var macTitle: String {
        self == .photos ? "Create from Images" : title
    }
}

/// A tool tile: a white symbol on a coloured rounded tile, the title and one line about it (as on iOS).
private struct ToolTile: View {
    let tool: PDFTool
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: tool.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(tint.gradient, in: .rect(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(tool.macTitle)
                    .font(.callout.weight(.semibold))
                Text(tool.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 10))
        .contentShape(.rect(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A file in the lists: a thumbnail of its first page, its name, where it is and when it was changed.
private struct FileRow: View {
    let url: URL
    let pinned: Bool

    @State private var thumbnail: NSImage?
    @State private var modified: Date?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(for: .pdf)).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: 30, height: 38)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
                    if pinned {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
                            .accessibilityLabel("Pinned")
                    }
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 2)
        .task(id: url) { await load() }
    }

    private var detail: String {
        let folder = url.deletingLastPathComponent().lastPathComponent
        guard let modified else { return folder }
        return "\(folder) · \(modified.formatted(date: .abbreviated, time: .omitted))"
    }

    private func load() async {
        let (date, image) = await Self.preview(of: url)
        modified = date
        thumbnail = image.map { NSImage(cgImage: $0, size: .zero) }
    }

    /// The file's date and a small picture of its first page, read away from the main thread (a protected file has
    /// no picture: its icon is shown).
    @concurrent
    private nonisolated static func preview(of url: URL) async -> (Date?, CGImage?) {
        FileAccess.with(url) {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let document = PDFDocument(url: url), !document.isLocked, let page = document.page(at: 0) else {
                return (date, nil)
            }
            let picture = page.thumbnail(of: CGSize(width: 60, height: 76), for: .cropBox)
            return (date, picture.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }
    }
}
