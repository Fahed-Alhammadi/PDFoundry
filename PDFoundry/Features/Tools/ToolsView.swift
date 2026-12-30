import PhotosUI
import SwiftUI

/// The Tools tab: a grid of whole-file tools, grouped.
struct ToolsView: View {
    @Environment(DocumentStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var job = Job()
    @State private var showScanner = false
    @State private var scanProblem: ScanProblem?
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var picker: PickerRequest?
    /// What the picker chose, waiting for the picker to finish closing before the next sheet opens.
    @State private var chosen: (PDFTool, [PDFItem])?
    @State private var mergeCandidates: [PDFItem]?
    @State private var extractSource: PDFItem?
    @State private var splitSource: PDFItem?
    @State private var protectSource: PDFItem?
    @State private var compressSource: PDFItem?
    @State private var exportSource: PDFItem?
    @State private var confirmation: String?
    @State private var errorMessage: String?
    @State private var photosNotice: String?
    /// The document camera stopped with an error: said once it has closed.
    @State private var scanFailed = false
    @State private var confirmationTask: Task<Void, Never>?

    /// The tools in rows of `width`; a tool left over gets a row of its own.
    static func rows(_ tools: [PDFTool], width: Int) -> [[PDFTool]] {
        stride(from: 0, to: tools.count, by: width).map { Array(tools[$0..<min($0 + width, tools.count)]) }
    }

    /// Two beside each other on a phone, one at the accessibility text sizes, a whole group on iPad.
    private var rowWidth: Int { typeSize.isAccessibilitySize ? 1 : sizeClass == .regular ? 3 : 2 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    ForEach(ToolSection.allCases) { section in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(section.title)
                                .font(.title3.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)
                            ForEach(Self.rows(section.tools, width: rowWidth), id: \.self) { row in
                                HStack(spacing: 12) {
                                    ForEach(row) { tool in
                                        Button { run(tool) } label: {
                                            ToolTile(tool: tool, tile: section.tile, isWide: row.count == 1)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                // The tiles of a row are as high as the highest one.
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .onField()
            .navigationTitle("Tools")
            .overlay(alignment: .bottom) { banner }
            .animation(reduceMotion ? nil : .snappy, value: confirmation)
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 30, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            run("Creating PDF…") { job in
                let made = try await store.createFromPhotos(items) { job.progress($0, $1) }
                confirm(created: made.url)
                photosNotice = made.notice
            }
        }
        .fullScreenCover(isPresented: $showScanner, onDismiss: { scanProblem = .after(failed: &scanFailed) }) {
            DocumentScanner { scan in
                run("Creating PDF…") { job in
                    confirm(created: try await store.createFromScan(pageCount: scan.pageCount) { job.progress($0, $1) } page: { scan.imageOfPage(at: $0) })
                }
            } onFail: {
                scanFailed = true
            }
            .ignoresSafeArea()
        }
        .scanProblemAlert($scanProblem)
        .photosNoticeAlert($photosNotice)
        .sheet(item: $picker, onDismiss: openChosen) { request in
            DocumentPicker(
                title: request.tool.title,
                multiple: request.tool == .merge,
                minimum: request.tool == .merge ? 2 : 1,
                confirmTitle: "Next",
                // Merge can't use protected files. Protect works on the real file, so one from Files is opened
                // in place (and listed), never a copy that would leave the real file unprotected.
                allowsLocked: request.tool != .merge,
                // Tools that change the real file open one from Files in place, never a copy.
                opensInPlace: request.tool == .protect || request.tool.readerTool != nil,
                changeVerb: request.tool == .protect ? "protected" : "changed"
            ) { items in
                chosen = (request.tool, items)
            }
        }
        .sheet(item: Binding(get: { mergeCandidates.map(MergeRequest.init) }, set: { mergeCandidates = $0?.items })) { request in
            MergeSheet(items: request.items) { ordered, name, deleteOriginals in
                run("Merging…") { job in
                    let url = try await store.merge(ordered, named: name, deleteOriginals: deleteOriginals) { job.progress($0, $1) }
                    confirm(created: url, verb: "Merged into")
                }
            }
        }
        .sheet(item: $extractSource) { source in
            ExtractPagesView(item: source) { created in
                show(confirmation: "Saved \(created.pageCount == 1 ? "1 page" : "\(created.pageCount) pages") as “\(created.name)” in Documents.")
            }
            .presentationSizing(.page)
        }
        .sheet(item: $splitSource) { source in
            SplitView(item: source) { created in
                show(confirmation: created.count == 1
                     ? "Saved “\(created[0].name)” in Documents."
                     : "Split “\(source.name)” into \(created.count) documents in Documents.")
            }
        }
        .sheet(item: $protectSource) { source in
            ProtectSheet(name: source.name, url: source.url) { password in
                do {
                    try await store.protect(source.url, password: password)
                    show(confirmation: "“\(source.name)” is now protected with a password.")
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
        }
        .sheet(item: $compressSource) { source in
            CompressView(item: source) { created in
                show(confirmation: "Saved “\(created.name)” in Documents.")
            }
        }
        .sheet(item: $exportSource) { source in
            ExportImagesView(item: source)
        }
        .jobProgress(job)
        .alert("Something Went Wrong", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var banner: some View {
        if let confirmation {
            Label(confirmation, systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .glassEffect()
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityAddTraits(.isStaticText)
        }
    }

    // MARK: Actions

    private func run(_ tool: PDFTool) {
        switch tool {
        case .scan:
            scanProblem = .current
            showScanner = scanProblem == nil
        case .photos: showPhotoPicker = true
        default: picker = PickerRequest(tool: tool)
        }
    }

    /// Opens the next step once the picker has closed, so the two sheets never overlap.
    private func openChosen() {
        guard let (tool, items) = chosen else { return }
        chosen = nil
        switch tool {
        case .merge where items.count >= 2: mergeCandidates = items
        case .extract: extractSource = items.first
        case .split: splitSource = items.first
        case .protect: protectSource = items.first
        case .compress: compressSource = items.first
        case .exportImages: exportSource = items.first
        case let tool where tool.readerTool != nil:
            if let item = items.first, let readerTool = tool.readerTool { store.open(item.url, with: readerTool) }
        default: break
        }
    }

    private func confirm(created url: URL, verb: String = "Saved") {
        show(confirmation: "\(verb) “\(url.deletingPathExtension().lastPathComponent)” in Documents.")
    }

    private func show(confirmation text: String) {
        confirmation = text
        confirmationTask?.cancel()
        confirmationTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { confirmation = nil }
        }
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func run(_ title: String, _ work: @escaping (Job) async throws -> Void) {
        job.run(title, work) { errorMessage = $0.localizedDescription }
    }
}

private struct PickerRequest: Identifiable {
    let tool: PDFTool
    var id: PDFTool { tool }
}

/// A tool tile: a white symbol on a coloured rounded tile, the title and one line about it.
private struct ToolTile: View {
    let tool: PDFTool
    let tile: Tile
    /// Alone in its row: the words stand beside the symbol.
    let isWide: Bool

    var body: some View {
        let layout = isWide ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        layout {
            SymbolTile(symbol: tool.symbol, tile: tile)
            VStack(alignment: .leading, spacing: 2) {
                Text(tool.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(tool.detail)
                    .font(.caption)
                    .foregroundStyle(Color(Look.muted))
            }
            .multilineTextAlignment(.leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isWide ? .leading : .topLeading)
        .panel()
        .contentShape(.rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }
}
