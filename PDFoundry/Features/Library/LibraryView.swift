import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct LibraryView: View {
    @Environment(DocumentStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(SettingsKey.librarySort) private var sort = LibrarySort.recent

    @State private var job = Job()
    @State private var searchText = ""
    @State private var isSelecting = false
    @State private var selection: Set<URL> = []

    @State private var showImporter = false
    @State private var showScanner = false
    @State private var scanProblem: ScanProblem?
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var mergeCandidates: [PDFItem]?
    @State private var renameTarget: PDFItem?
    @State private var renameText = ""
    @State private var deleteTargets: [PDFItem] = []
    @State private var errorMessage: String?
    @State private var photosNotice: String?
    /// What the share sheet is open for.
    @State private var shared: [URL] = []
    /// The document camera stopped with an error: said once it has closed.
    @State private var scanFailed = false

    /// Larger cards on iPad, where there is room for them. At the accessibility text sizes a document takes the whole
    /// width of a phone, so its name isn't cut.
    private var columns: [GridItem] {
        if typeSize.isAccessibilitySize { return [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)] }
        let minimum: CGFloat = sizeClass == .regular ? 210 : 150
        return [GridItem(.adaptive(minimum: minimum, maximum: minimum + 90), spacing: 14, alignment: .top)]
    }

    private var visibleItems: [PDFItem] { store.sorted(sort, matching: searchText) }
    /// Everything ticked, also what a search hides just now, in the order of the list.
    private var selectedItems: [PDFItem] { Self.selected(selection, in: store.sorted(sort, matching: "")) }

    static func selected(_ selection: Set<URL>, in items: [PDFItem]) -> [PDFItem] { items.filter { selection.contains($0.url) } }

    private var isAllSelected: Bool { !visibleItems.isEmpty && visibleItems.allSatisfy { selection.contains($0.url) } }

    var body: some View {
        @Bindable var store = store
        NavigationStack(path: $store.path) {
            content
                .navigationTitle(isSelecting ? selectionTitle : "Documents")
                .navigationDestination(for: URL.self) { url in
                    OpenDocument(url: url)
                }
                .searchable(text: $searchText, prompt: "Search documents")
                .toolbar { toolbar }
                .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
                .onField()
                .background {
                    // Not a menu command: the system keeps Command-O there for itself.
                    if store.path.isEmpty {
                        KeyboardShortcuts {
                            Button("Open from Files") { showImporter = true }
                                .keyboardShortcut("o")
                        }
                    }
                }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            // Opened where they are: nothing is copied into PDFoundry.
            perform {
                let opened = try await store.open(urls)
                if opened.count == 1 { store.path = opened }
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 30, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            run("Creating PDF…") { job in
                photosNotice = try await store.createFromPhotos(items) { job.progress($0, $1) }.notice
            }
        }
        .fullScreenCover(isPresented: $showScanner, onDismiss: { scanProblem = .after(failed: &scanFailed) }) {
            DocumentScanner { scan in
                run("Creating PDF…") { job in
                    try await store.createFromScan(pageCount: scan.pageCount) { job.progress($0, $1) } page: { scan.imageOfPage(at: $0) }
                }
            } onFail: {
                scanFailed = true
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: Binding(get: { !shared.isEmpty }, set: { if !$0 { finishSharing() } })) {
            ShareSheet(items: shared)
        }
        .scanProblemAlert($scanProblem)
        .photosNoticeAlert($photosNotice)
        .sheet(item: Binding(get: { mergeCandidates.map(MergeRequest.init) }, set: { mergeCandidates = $0?.items })) { request in
            MergeSheet(items: request.items) { ordered, name, deleteOriginals in
                run("Merging…") { job in
                    let url = try await store.merge(ordered, named: name, deleteOriginals: deleteOriginals) { job.progress($0, $1) }
                    endSelection()
                    store.path = [url]
                }
            }
        }
        .alert("Rename Document", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                guard let target = renameTarget else { return }
                perform { try await store.rename(target, to: renameText) }
            }
        }
        // An alert, in the middle of the screen: a confirmation dialog points at what it belongs to, and here that is the whole
        // screen, so it lay over the tab bar.
        .alert(deleteTitle, isPresented: Binding(get: { !deleteTargets.isEmpty }, set: { if !$0 { deleteTargets = [] } })) {
            Button("Delete", role: .destructive) {
                let targets = deleteTargets
                Task {
                    await store.delete(targets)
                    endSelection()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
        .alert("Something Went Wrong", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .alert(
            "Couldn't Open “\(store.openFailure?.name ?? "")”",
            isPresented: Binding(get: { store.openFailure != nil }, set: { if !$0 { store.openFailure = nil } })
        ) {
            Button("Open from Files") { showImporter = true }
            Button("OK", role: .cancel) {}
        } message: {
            Text((store.openFailure?.reason ?? "") + " You can try opening it from the Files app instead.")
        }
        .onChange(of: store.pendingOpen) { _, url in
            guard let url else { return }
            store.pendingOpen = nil
            endSelection()
            store.show(url)
        }
        .onChange(of: store.path) { Task { await store.settleReaders() } }
        .jobProgress(job)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if !store.isLoaded {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.items.isEmpty {
            ContentUnavailableView {
                Label("No Documents", systemImage: "doc.viewfinder")
            } description: {
                Text("Open a PDF from Files, scan paper with the camera, or build one from your photos.")
            } actions: {
                Button("Open from Files") { showImporter = true }
                    .buttonStyle(.glassProminent)
            }
        } else if visibleItems.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            let pinned = store.pinnedItems(in: visibleItems)
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    if pinned.isEmpty {
                        ForEach(visibleItems) { item in
                            cell(for: item)
                        }
                    } else {
                        // Pinned files first, in the order they were pinned; the rest in the chosen order.
                        Section {
                            ForEach(pinned) { item in
                                cell(for: item)
                            }
                        } header: {
                            sectionHeader("Pinned")
                        }
                        let others = store.unpinnedItems(in: visibleItems)
                        if !others.isEmpty {
                            Section {
                                ForEach(others) { item in
                                    cell(for: item)
                                }
                            } header: {
                                sectionHeader("Other Documents")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private func cell(for item: PDFItem) -> some View {
        Button {
            if isSelecting {
                toggle(item)
            } else {
                store.path.append(item.url)
            }
        } label: {
            DocumentCell(item: item, isSelecting: isSelecting, isSelected: selection.contains(item.url), isPinned: store.isPinned(item))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !isSelecting { actions(for: item) }
        }
        .accessibilityLabel([item.name, store.isPinned(item) ? "Pinned" : nil, item.detail, item.place].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(selection.contains(item.url) ? .isSelected : [])
        .overlay(alignment: .bottomTrailing) {
            // Beside the document, not in its button, so each takes its own taps.
            if !isSelecting {
                Menu {
                    actions(for: item)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .padding(6)
                        .frame(width: DocumentCell.menuWidth, height: 44, alignment: .bottomTrailing)
                        .contentShape(.rect)
                        .padding(6)
                }
                .tint(.primary)
                .accessibilityLabel("Actions for \(item.name)")
            }
        }
    }

    /// What can be done with a document: in the menu of its ... button, and when it is pressed and held.
    @ViewBuilder
    private func actions(for item: PDFItem) -> some View {
        Button("Open", systemImage: "doc.text") { store.path.append(item.url) }
        if store.isPinned(item) {
            Button("Unpin", systemImage: "pin.slash") { store.unpin(item) }
        } else {
            Button("Pin", systemImage: "pin") { store.pin(item) }
        }
        if item.isExternal {
            // A file that lives elsewhere: it is renamed, shared and deleted in the Files app.
            Button("Save a Copy in PDFoundry", systemImage: "square.and.arrow.down") {
                perform { try await store.saveCopy(of: item) }
            }
        } else {
            Button("Rename", systemImage: "pencil") {
                renameText = item.name
                renameTarget = item
            }
            Button("Duplicate", systemImage: "plus.square.on.square") {
                perform { try await store.duplicate(item) }
            }
        }
        Button("Merge with Others", systemImage: "arrow.triangle.merge") {
            isSelecting = true
            selection = [item.url]
        }
        if item.isExternal {
            Divider()
            Button("Remove from PDFoundry", systemImage: "minus.circle") {
                Task { await store.forget([item]) }
            }
        } else {
            ShareLink(item: item.url) { Label("Share", systemImage: "square.and.arrow.up") }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { deleteTargets = [item] }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(isAllSelected ? "Deselect All" : "Select All") {
                    let visible = Set(visibleItems.map(\.url))
                    selection = isAllSelected ? selection.subtracting(visible) : selection.union(visible)
                }
                .disabled(visibleItems.isEmpty)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { endSelection() }
                    .keyboardShortcut(.cancelAction)
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Merge", systemImage: "arrow.triangle.merge") { mergeCandidates = selectedItems }
                    .disabled(selectedItems.count < 2)
                Spacer()
                Button("Share", systemImage: "square.and.arrow.up") { share(selectedItems) }
                    .disabled(selectedItems.isEmpty)
                Spacer()
                Button("Delete", systemImage: "trash", role: .destructive) { deleteTargets = selectedItems }
                    .disabled(selectedItems.isEmpty)
                    .keyboardShortcut(.delete)
            }
        } else {
            ToolbarItem(placement: .topBarLeading) {
                Button("Select") { isSelecting = true }
                    .disabled(store.items.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Sort", systemImage: "arrow.up.arrow.down") {
                    Picker("Sort By", selection: $sort) {
                        ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Add", systemImage: "plus") {
                    Button("Open from Files", systemImage: "folder") { showImporter = true }
                    Button("Scan Document", systemImage: "document.viewfinder") {
                        scanProblem = .current
                        showScanner = scanProblem == nil
                    }
                    Button("Create from Photos", systemImage: "photo.on.rectangle") { showPhotoPicker = true }
                }
            }
        }
    }

    // MARK: Actions

    private var selectionTitle: String {
        selectedItems.isEmpty ? "Select Documents" : "\(selectedItems.count) Selected"
    }

    private var deleteTitle: String {
        if deleteTargets.allSatisfy(\.isExternal) {
            return deleteTargets.count == 1 ? "Remove “\(deleteTargets[0].name)” from PDFoundry?" : "Remove \(deleteTargets.count) files from PDFoundry?"
        }
        return deleteTargets.count == 1 ? "Delete “\(deleteTargets[0].name)”?" : "Delete \(deleteTargets.count) documents?"
    }

    private var deleteMessage: String {
        let external = deleteTargets.filter(\.isExternal).count
        if external == deleteTargets.count { return "The files stay where they are." }
        if external > 0 { return "Documents kept in PDFoundry are deleted and can't be brought back. Files opened from elsewhere stay where they are." }
        return "This can't be undone."
    }

    /// Shares the ticked documents. A file opened where it lives is shared as a copy, as its own address can't be handed on.
    private func share(_ items: [PDFItem]) {
        run("Preparing…") { _ in
            var files: [URL] = []
            do {
                for item in items { files.append(try await store.shareableFile(for: item)) }
            } catch {
                files.forEach(TemporaryFiles.remove)
                throw error
            }
            shared = files
        }
    }

    private func toggle(_ item: PDFItem) {
        if selection.contains(item.url) {
            selection.remove(item.url)
        } else {
            selection.insert(item.url)
        }
    }

    private func finishSharing() {
        // Only the copies: a document's own folder is not a temporary one.
        shared.forEach(TemporaryFiles.remove)
        shared = []
    }

    private func endSelection() {
        isSelecting = false
        selection = []
    }

    private func run(_ title: String, _ work: @escaping (Job) async throws -> Void) {
        job.run(title, work) { errorMessage = $0.localizedDescription }
    }

    private func perform(_ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct MergeRequest: Identifiable {
    let items: [PDFItem]
    var id: [URL] { items.map(\.url) }
}

// MARK: - Cell

struct DocumentCell: View {
    let item: PDFItem
    let isSelecting: Bool
    let isSelected: Bool
    var isPinned = false

    /// Kept free at the bottom right for the ... button.
    static let menuWidth: CGFloat = 44

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 14) {
                    card.frame(width: 104)
                    details
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    card
                    details
                }
            }
        }
        .padding(9)
        .panel()
        .overlay {
            if isSelected { RoundedRectangle(cornerRadius: 22).strokeBorder(Color.accentColor, lineWidth: 3) }
        }
        .contentShape(.rect(cornerRadius: 22))
    }

    private var card: some View {
        DocumentThumbnail(item: item)
            .aspectRatio(0.76, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Color(Look.line), lineWidth: 1)
            }
            .overlay(alignment: .topLeading) {
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(Color.accentColor, in: .circle)
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.25))
                        .padding(8)
                }
            }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(typeSize.isAccessibilitySize ? 6 : 2, reservesSpace: !typeSize.isAccessibilitySize)
                .multilineTextAlignment(.leading)
            Text(item.detail)
                .font(.caption)
                .foregroundStyle(Color(Look.muted))
                .padding(.trailing, isSelecting ? 0 : Self.menuWidth)
            if let location = item.place {
                Label(location, systemImage: "folder")
                    .font(.caption2)
                    .foregroundStyle(Color(Look.muted))
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    .padding(.trailing, isSelecting ? 0 : Self.menuWidth)
            }
        }
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

struct DocumentThumbnail: View {
    let item: PDFItem
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private var isWide: Bool { image.map { $0.size.width > $0.size.height } ?? false }

    var body: some View {
        // A page on its side stands out from the card, which is as high as an upright page.
        (isWide ? Color(.systemGray5) : .white)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: item.isLocked ? "lock.doc" : "doc.richtext")
                        .font(.largeTitle)
                        .foregroundStyle(.gray.opacity(0.5))
                }
            }
            .task(id: item) {
                image = await Thumbnailer.thumbnail(for: item, scale: displayScale)
            }
    }
}

// MARK: - Merge

struct MergeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var items: [PDFItem]
    @State private var name = "Merged Document"
    @State private var deleteOriginals = false
    let onMerge: ([PDFItem], String, Bool) -> Void

    private var totalPages: Int { items.reduce(0) { $0 + $1.pageCount } }

    /// Deleting originals only applies to documents kept in PDFoundry. Files that live elsewhere (opened in place or
    /// picked in Files) are never deleted, so the switch isn't offered when there are only those.
    static func offersDeletingOriginals(_ items: [PDFItem]) -> Bool {
        items.contains { !$0.isExternal && !$0.isPicked }
    }

    var body: some View {
        SheetStack {
            PanelList {
                Section("Name") {
                    TextField("Merged Document", text: $name)
                }
                Section {
                    ForEach(items) { item in
                        HStack(spacing: 12) {
                            DocumentThumbnail(item: item)
                                .frame(width: 34, height: 44)
                                .clipShape(.rect(cornerRadius: 4))
                                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary) }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).lineLimit(1)
                                Text(item.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onMove { items.move(fromOffsets: $0, toOffset: $1) }
                } header: {
                    Text("Order")
                } footer: {
                    Text("Drag to rearrange. The merged document will have \(totalPages) pages.")
                }
                if Self.offersDeletingOriginals(items) {
                    Section {
                        Toggle("Delete Originals After Merging", isOn: $deleteOriginals)
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Merge \(items.count) Documents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Merge") {
                        onMerge(items, name, deleteOriginals && Self.offersDeletingOriginals(items))
                        dismiss()
                    }
                    .disabled(DocumentStore.sanitized(name).isEmpty)
                }
            }
        }
    }
}

// MARK: - Scanner

/// Why Scan Document can't start, checked only when the user taps it. Nothing is asked here: the document camera
/// asks for camera access itself.
enum ScanProblem: Equatable {
    /// The device has no camera that can scan documents.
    case unsupported
    /// Camera access was turned off.
    case cameraOff
    /// The document camera stopped with an error.
    case failed

    static func find(isSupported: Bool, isBlocked: Bool) -> ScanProblem? {
        if !isSupported { return .unsupported }
        return isBlocked ? .cameraOff : nil
    }

    static var current: ScanProblem? {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        return find(isSupported: VNDocumentCameraViewController.isSupported, isBlocked: status == .denied || status == .restricted)
    }

    /// What to say once the document camera has closed: why it can't be used, or that it failed. Clears `failed`.
    static func after(failed: inout Bool) -> ScanProblem? {
        defer { failed = false }
        return current ?? (failed ? .failed : nil)
    }

    var title: String {
        switch self {
        case .failed: "The scan didn't work"
        case .unsupported: "Scanning isn't available here"
        case .cameraOff: "Camera access is off"
        }
    }

    var message: String {
        switch self {
        case .failed: "The camera stopped before the scan was finished, so nothing was saved. Please try again."
        case .unsupported: "This device has no camera that can scan documents. Use Create from Photos to make a PDF from pictures instead."
        case .cameraOff: "PDFoundry needs the camera to scan paper. You can turn it on in Settings."
        }
    }
}

extension View {
    /// Says why Scan Document can't start, and offers Settings when that is where to change it.
    func scanProblemAlert(_ problem: Binding<ScanProblem?>) -> some View {
        alert(problem.wrappedValue?.title ?? "",
              isPresented: Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } }),
              presenting: problem.wrappedValue) { problem in
            if problem == .cameraOff {
                Button("Open Settings", action: openAppSettings)
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { problem in
            Text(problem.message)
        }
    }
}

extension View {
    /// Says which chosen photos are not in the new document.
    func photosNoticeAlert(_ notice: Binding<String?>) -> some View {
        alert("Some Photos Were Left Out", isPresented: Binding(get: { notice.wrappedValue != nil }, set: { if !$0 { notice.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(notice.wrappedValue ?? "")
        }
    }
}

/// PDFoundry's own page in the Settings app.
func openAppSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
}

/// The system document camera. It asks for camera access itself, when the user taps Scan.
struct DocumentScanner: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    /// The pages are read from the scan one at a time.
    let onScan: (VNDocumentCameraScan) -> Void
    let onFail: () -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private let parent: DocumentScanner

        init(_ parent: DocumentScanner) {
            self.parent = parent
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            parent.dismiss()
            if scan.pageCount > 0 { parent.onScan(scan) }
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            parent.dismiss()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            parent.onFail()
            parent.dismiss()
        }
    }
}

/// The open document: a new reader for each, also when one takes another's place.
private struct OpenDocument: View {
    @Environment(DocumentStore.self) private var store
    let url: URL

    var body: some View {
        ReaderView(url: url, model: store.keptReader(for: url)).id(url).id(store.visit)
    }
}
