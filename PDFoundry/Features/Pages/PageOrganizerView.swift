import PDFKit
import PhotosUI
import SwiftUI

/// Reorder, rotate, crop, duplicate, extract, add and delete pages.
struct PageOrganizerView: View {
    private struct PageItem: Identifiable {
        let id: UUID
        let page: PDFPage
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(DocumentStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    let model: ReaderModel

    @State private var pages: [PageItem] = []
    @State private var selection: Set<UUID> = []
    @State private var renderVersion = 0
    /// Draws the thumbnails away from the main thread, from the document as it is now.
    @State private var renderer: PageRenderer?
    @State private var confirmDelete = false
    @State private var notice: String?
    @State private var cropTarget: CropTarget?
    @State private var askWhereTo = false
    @State private var moveTarget = ""
    @State private var showPicker = false
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showScanner = false
    @State private var scanProblem: ScanProblem?
    @State private var scanFailed = false
    @State private var job = Job()

    private struct CropTarget: Identifiable {
        let index: Int
        var id: Int { index }
    }

    /// Larger thumbnails on iPad, where there is room for them.
    private var isWide: Bool { sizeClass == .regular }
    private var thumbnailHeight: CGFloat { isWide ? 250 : 150 }
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: isWide ? 190 : 104, maximum: isWide ? 260 : 160), spacing: isWide ? 24 : 16)]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(Array(pages.enumerated()), id: \.element.id) { index, item in
                        cell(item, number: index + 1)
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(selection.isEmpty ? "Pages" : "\(selection.count) Selected")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .top) {
                VStack(spacing: 4) {
                    if let problem = model.saveProblem {
                        // Closes the sheet: the reader then asks what to do.
                        SaveProblemNotice(problem: problem) { dismiss() }
                    }
                    HStack(spacing: 12) {
                        Text(notice ?? hint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(selection.count == pages.count ? "Deselect All" : "Select All") {
                            selection = selection.count == pages.count ? [] : Set(pages.map(\.id))
                        }
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44)
                        .keyboardShortcut("a")
                    }
                    .padding(.horizontal, 18)
                }
            }
            .onChange(of: notice) { _, notice in
                if let notice { AccessibilityNotification.Announcement(notice).post() }
            }
            .onChange(of: model.saveProblem) { _, problem in
                if let problem { AccessibilityNotification.Announcement(problem.notice).post() }
            }
            .safeAreaInset(edge: .bottom) { actionBar }
            .confirmationDialog(
                selection.count == 1 ? "Delete this page?" : "Delete \(selection.count) pages?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive, action: deleteSelected)
            } message: {
                Text(selection.count == 1 ? "Undo brings it back while the document is open." : "Undo brings them back while the document is open.")
            }
        }
        .sheet(item: $cropTarget) { target in
            CropSheet(model: model, pageIndex: target.index) {
                // Saved and undoable at once by the reader; the thumbnails show the new crop.
                redraw()
                notice = nil
            }
        }
        .alert(selection.count == 1 ? "Move Page" : "Move \(selection.count) Pages", isPresented: $askWhereTo) {
            TextField("Page number", text: $moveTarget)
                .keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Move", action: moveSelected)
        } message: {
            Text(selection.count == 1 ? "It becomes the page with this number, 1 to \(pages.count)."
                 : "The first of them becomes the page with this number, 1 to \(pages.count - selection.count + 1). The others follow it.")
        }
        .sheet(isPresented: $showPicker) {
            DocumentPicker(title: "Add from PDF", multiple: false) { items in
                guard let item = items.first else { return }
                add("Adding Pages…") { _ in (await DocumentStore.readCoordinated(item.url), item.name, 0) }
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 30, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            addPictures(count: items.count) { try? await items[$0].loadTransferable(type: Data.self).flatMap(UIImage.init(data:)) }
        }
        .fullScreenCover(isPresented: $showScanner, onDismiss: { scanProblem = .after(failed: &scanFailed) }) {
            DocumentScanner { scan in
                addPictures(count: scan.pageCount) { scan.imageOfPage(at: $0) }
            } onFail: {
                scanFailed = true
            }
            .ignoresSafeArea()
        }
        .scanProblemAlert($scanProblem)
        .jobProgress(job)
        .interactiveDismissDisabled(job.isRunning)
        .onAppear {
            model.isOrganizing = true
            reload()
            redraw()
        }
    }

    private func cell(_ item: PageItem, number: Int) -> some View {
        let isSelected = selection.contains(item.id)
        return Button {
            if isSelected {
                selection.remove(item.id)
            } else {
                selection.insert(item.id)
            }
        } label: {
            VStack(spacing: 6) {
                PageThumbnail(renderer: renderer, index: number - 1, version: renderVersion)
                    .overlay {
                        Rectangle().strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: isSelected ? 3 : 1)
                    }
                    .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
                    .overlay(alignment: .topTrailing) {
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .font(.title3)
                                .padding(5)
                        }
                    }
                    .padding(.horizontal, 4)
                    .frame(height: thumbnailHeight)
                Text("\(number)")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            }
        }
        .buttonStyle(.plain)
        .draggable(item.id.uuidString)
        .dropDestination(for: String.self) { ids, _ in
            guard let first = ids.first, let source = UUID(uuidString: first) else { return false }
            return move(source, onto: item.id)
        }
        .accessibilityLabel("Page \(number)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu("Add", systemImage: "plus") {
                Button("Add Blank Page", systemImage: "doc.badge.plus", action: addBlankPage)
                Button("Add from PDF", systemImage: "doc.on.doc") { showPicker = true }
                Button("Add from Photos", systemImage: "photo.on.rectangle") { showPhotoPicker = true }
                Button("Scan Pages", systemImage: "document.viewfinder") {
                    scanProblem = .current
                    showScanner = scanProblem == nil
                }
            }
        }
        ToolbarItemGroup(placement: .topBarLeading) {
            Button("Undo", systemImage: "arrow.uturn.backward") { step(model.undo) }
                .disabled(!model.canUndo)
                .keyboardShortcut("z", modifiers: .command)
            Button("Redo", systemImage: "arrow.uturn.forward") { step(model.redo) }
                .disabled(!model.canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    /// The page actions, each with its title.
    private var actionBar: some View {
        ViewThatFits(in: .horizontal) {
            BarItemGrid(items: actions, titleSize: 11, rows: 1)
            BarItemGrid(items: actions, titleSize: 10, rows: 1)
            BarItemGrid(items: actions, titleSize: 11, rows: 2)
            BarItemGrid(items: actions, titleSize: 10, rows: 2)
        }
        .padding(.horizontal, 6)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private var actions: [BarItem] {
        [
            BarItem("Rotate Left", symbol: "rotate.left") { rotate(by: -90) },
            BarItem("Rotate Right", symbol: "rotate.right") { rotate(by: 90) },
            BarItem("Crop", symbol: "crop") {
                guard requireSelection(), let first = selectedIndexes.first else { return }
                cropTarget = CropTarget(index: first)
            },
            BarItem("Move to…", symbol: "arrow.up.arrow.down.square") {
                guard requireSelection() else { return }
                if selection.count == pages.count {
                    notice = "Every page is selected, so there is nowhere to move them."
                } else {
                    moveTarget = ""
                    askWhereTo = true
                }
            },
            BarItem("Duplicate", symbol: "plus.square.on.square", action: duplicateSelected),
            BarItem("Extract", symbol: "arrow.up.doc", action: extractSelected),
            BarItem("Delete", symbol: "trash") {
                guard requireSelection() else { return }
                if selection.count >= pages.count {
                    notice = "A document needs at least one page."
                } else {
                    confirmDelete = true
                }
            },
        ]
    }

    private var hint: String {
        selection.count > 1 ? "Drag one of the selected pages to move them together." : "Tap to select. Drag a page onto another to move it."
    }

    // MARK: Actions

    private var document: PDFDocument? { model.document }

    private var selectedIndexes: [Int] {
        pages.indices.filter { selection.contains(pages[$0].id) }
    }

    /// Rebuilds the grid from the document, keeping the identity of pages already shown.
    private func reload() {
        guard let document else { return }
        var known: [ObjectIdentifier: UUID] = [:]
        for item in pages { known[ObjectIdentifier(item.page)] = item.id }
        pages = (0..<document.pageCount).compactMap { index in
            document.page(at: index).map { PageItem(id: known[ObjectIdentifier($0)] ?? UUID(), page: $0) }
        }
        selection.formIntersection(pages.map(\.id))
    }

    /// Every change is saved by the reader as it is made, and is one Undo step.
    private func changed() {
        notice = nil
        reload()
        redraw()
    }

    /// The thumbnails are drawn again; each stays as it is until its new picture is there.
    private func redraw() {
        renderer = model.pageRenderer()
        renderVersion += 1
    }

    /// Undo or Redo. The step may be any change of the document, a mark as well as a page.
    private func step(_ change: () -> Void) {
        change()
        withAnimation(reduceMotion ? nil : .snappy) { changed() }
    }

    private func requireSelection() -> Bool {
        if selection.isEmpty {
            notice = "Select one or more pages first."
            return false
        }
        return true
    }

    private func rotate(by degrees: Int) {
        guard requireSelection() else { return }
        model.rotatePages(selectedIndexes, by: degrees)
        changed()
    }

    private func duplicateSelected() {
        guard requireSelection() else { return }
        model.duplicatePages(selectedIndexes)
        changed()
    }

    private func deleteSelected() {
        guard selection.count < pages.count else { return }
        model.deletePages(selectedIndexes)
        selection = []
        changed()
    }

    private func extractSelected() {
        guard requireSelection() else { return }
        let indexes = selectedIndexes
        Task {
            do {
                let url = try await model.extract(indexes, into: store)
                notice = "Saved \(indexes.count == 1 ? "1 page" : "\(indexes.count) pages") as “\(url.deletingPathExtension().lastPathComponent)”."
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    /// New pages go after the last selected page, or at the end.
    private var insertionIndex: Int { (selectedIndexes.last ?? pages.count - 1) + 1 }

    private func addBlankPage() {
        model.insertBlankPage(at: insertionIndex)
        changed()
    }

    private func moveSelected() {
        let last = pages.count - selection.count + 1
        guard let index = GoToPageSheet.index(for: moveTarget, of: last) else {
            notice = "Enter a number from 1 to \(last)."
            return
        }
        model.movePages(selectedIndexes, toPage: index + 1)
        withAnimation(reduceMotion ? nil : .snappy) { changed() }
        notice = "Moved to page \(index + 1)."
    }

    /// Adds every page of the PDF that `read` brings (its bytes, its name and how many pictures were left out of it), as one
    /// Undo step.
    private func add(_ title: String, _ read: @escaping (Job) async throws -> (Data?, String, Int)) {
        let place = insertionIndex
        job.run(title) { job in
            let (data, name, skipped) = try await read(job)
            try Task.checkCancellation()
            let count = try model.insertPages(of: try PDFOperations.unprotected(data, name: name), at: place)
            changed()
            notice = count == 1 ? "Added 1 page." : "Added \(count) pages."
            if skipped > 0 { notice? += skipped == 1 ? " 1 picture couldn't be read." : " \(skipped) pictures couldn't be read." }
        } failed: { error in
            notice = error.localizedDescription
        }
    }

    private func addPictures(count: Int, next: @escaping @MainActor @Sendable (Int) async -> UIImage?) {
        add("Adding Pages…") { job in
            let file = try TemporaryFiles.newFile()
            defer { TemporaryFiles.remove(file) }
            let skipped = try await PicturePDF.write(count: count, to: file, progress: { job.progress($0, $1) }, next: next)
            return (try Data(contentsOf: file), "Pictures", skipped)
        }
    }

    private func move(_ source: UUID, onto target: UUID) -> Bool {
        guard source != target,
              let from = pages.firstIndex(where: { $0.id == source }),
              let to = pages.firstIndex(where: { $0.id == target }) else { return false }
        if selection.contains(source), selection.count > 1 {
            guard !selection.contains(target) else { return false }
            model.movePages(selectedIndexes, dragged: from, onto: to)
        } else {
            model.movePage(from: from, to: to)
        }
        withAnimation(reduceMotion ? nil : .snappy) { changed() }
        return true
    }
}

private struct PageThumbnail: View {
    let renderer: PageRenderer?
    let index: Int
    let version: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.white.aspectRatio(0.77, contentMode: .fit)
            }
        }
        .task(id: version) {
            if let drawn = await renderer?.thumbnail(at: index), !Task.isCancelled { image = drawn }
        }
    }
}
