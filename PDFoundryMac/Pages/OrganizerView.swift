import AppKit
import PDFKit
import SwiftUI

// MARK: - Page changes on the model

extension ReaderModel {
    /// Moves the pages at `source` to before `destination` (as a list's move does): the sidebar and the organizer.
    /// One Undo step. Pending redaction boxes ask first; the move waits for the answer.
    func movePages(from source: IndexSet, to destination: Int) {
        guard canEdit, document != nil, !source.isEmpty, !askAboutRedactions(before: .organizePages) else { return }
        changePages { document in
            var order = (0..<document.pageCount).compactMap { document.page(at: $0) }
            let moving = source.sorted().filter { $0 < order.count }.map { order[$0] }
            let insertAt = destination - source.filter { $0 < destination }.count
            order.removeAll { page in moving.contains { $0 === page } }
            order.insert(contentsOf: moving, at: max(0, min(insertAt, order.count)))
            for (index, page) in order.enumerated() {
                let current = document.index(for: page)
                guard current != index, current != NSNotFound else { continue }
                document.removePage(at: current)
                document.insert(page, at: index)
            }
        }
    }

    /// Turns the pages at `indexes` by `degrees` (a multiple of 90; negative turns left), as one Undo step.
    @discardableResult
    func rotatePages(_ indexes: [Int], by degrees: Int) -> Bool {
        changePages { document in
            for index in Set(indexes) {
                guard let page = document.page(at: index) else { continue }
                page.rotation = ((page.rotation + degrees) % 360 + 360) % 360
            }
        }
    }

    /// Puts a copy of each page at `indexes` right after it, as one Undo step.
    @discardableResult
    func duplicatePages(_ indexes: [Int]) -> Bool {
        changePages { document in
            for index in Set(indexes).sorted().reversed() {
                guard let copy = document.page(at: index)?.copy() as? PDFPage else { continue }
                document.insert(copy, at: index + 1)
            }
        }
    }

    /// Deletes the pages at `indexes`, as one Undo step (Undo puts the same pages back, with their marks). Refused
    /// when it would delete every page: a PDF needs at least one.
    @discardableResult
    func deletePages(_ indexes: [Int]) -> Bool {
        guard let document else { return false }
        let doomed = Set(indexes).filter { $0 >= 0 && $0 < document.pageCount }
        guard !doomed.isEmpty, doomed.count < document.pageCount else { return false }
        return changePages { document in
            for index in doomed.sorted().reversed() { document.removePage(at: index) }
        }
    }

    /// Adds an empty page at `index`, the size of the page before it (or after it, at the start), as one Undo step.
    @discardableResult
    func insertBlankPage(at index: Int) -> Bool {
        changePages { document in
            let at = max(0, min(index, document.pageCount))
            let blank = PDFPage()
            if let neighbour = document.page(at: max(0, at - 1)) {
                blank.setBounds(neighbour.bounds(for: .mediaBox), for: .mediaBox)
            }
            document.insert(blank, at: at)
        }
    }
}

// MARK: - Organizer state

/// What the organizer shows and does: the selection (the Mac's clicks) and the page actions on it. The selection
/// follows pages, not positions, so it stays on the same pages when they move.
@Observable
final class OrganizerState {
    let model: ReaderModel

    /// The selected pages.
    private(set) var selection: Set<ObjectIdentifier> = []
    /// The page clicked last, where a ⇧-click range starts.
    @ObservationIgnored private var anchor: ObjectIdentifier?
    /// Goes up after every change, so thumbnails are drawn again (rotation, crop).
    private(set) var version = 0
    /// A line under the grid: what to do, or why something didn't happen.
    var notice: String?

    init(model: ReaderModel) {
        self.model = model
    }

    var pages: [PDFPage] {
        _ = version
        guard let document = model.document else { return [] }
        return (0..<document.pageCount).compactMap { document.page(at: $0) }
    }

    var selectedIndexes: [Int] {
        pages.enumerated().filter { selection.contains(ObjectIdentifier($0.element)) }.map(\.offset)
    }

    func isSelected(_ page: PDFPage) -> Bool { selection.contains(ObjectIdentifier(page)) }

    // MARK: Selection

    /// A click on page `index`: alone it selects only that page; ⌘ adds or removes it; ⇧ adds the pages from the
    /// last click to this one.
    func click(_ index: Int, command: Bool = false, shift: Bool = false) {
        let all = pages
        guard all.indices.contains(index) else { return }
        let id = ObjectIdentifier(all[index])
        if shift, let anchor, let from = all.firstIndex(where: { ObjectIdentifier($0) == anchor }) {
            let range = min(from, index)...max(from, index)
            selection.formUnion(range.map { ObjectIdentifier(all[$0]) })
            notice = nil
            return
        }
        if command {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
        anchor = id
        notice = nil
    }

    func selectAll() {
        selection = Set(pages.map(ObjectIdentifier.init))
    }

    func deselectAll() {
        selection = []
        anchor = nil
    }

    // MARK: Actions

    var canDelete: Bool { !selection.isEmpty && selection.count < pages.count }

    private func requireSelection() -> Bool {
        if selection.isEmpty { notice = "Select one or more pages first." }
        return !selection.isEmpty
    }

    private func changed(_ done: Bool) {
        if done { notice = nil }
        // Pages that are gone leave the selection.
        selection.formIntersection(pages.map(ObjectIdentifier.init))
        version &+= 1
    }

    func rotate(by degrees: Int) {
        guard requireSelection() else { return }
        changed(model.rotatePages(selectedIndexes, by: degrees))
    }

    func duplicate() {
        guard requireSelection() else { return }
        changed(model.duplicatePages(selectedIndexes))
    }

    /// Deletes the selected pages; false (nothing deleted) when none is selected or they are all the pages.
    @discardableResult
    func delete() -> Bool {
        guard requireSelection() else { return false }
        guard canDelete else {
            notice = "A PDF needs at least one page, so not every page can be deleted."
            return false
        }
        let done = model.deletePages(selectedIndexes)
        if done { deselectAll() }
        changed(done)
        return done
    }

    /// Adds a blank page after the selection (or at the end), and selects it.
    func addBlankPage() {
        let at = (selectedIndexes.last ?? pages.count - 1) + 1
        let done = model.insertBlankPage(at: at)
        changed(done)
        if done, let page = model.document?.page(at: at) {
            selection = [ObjectIdentifier(page)]
            anchor = ObjectIdentifier(page)
        }
    }

    /// Page `dragged` dropped on page `target`: the selected pages move there if the dragged page is one of them,
    /// otherwise only the dragged page. They take the target's place. One Undo step.
    @discardableResult
    func drop(dragged: Int, onto target: Int) -> Bool {
        let all = pages
        guard all.indices.contains(dragged), all.indices.contains(target) else { return false }
        let moving = isSelected(all[dragged]) ? selectedIndexes : [dragged]
        guard !(moving.count == 1 && moving[0] == target), let first = moving.first else { return false }
        let destination = first < target ? target + 1 : target
        let before = all.map(ObjectIdentifier.init)
        model.movePages(from: IndexSet(moving), to: destination)
        let after = pages.map(ObjectIdentifier.init)
        changed(after != before)
        return after != before
    }

    func undo() {
        model.undo()
        changed(true)
    }

    func redo() {
        model.redo()
        changed(true)
    }

    /// The thumbnails show a crop made in the crop sheet.
    func cropped() { changed(true) }

    /// Opens the selected pages as a new untitled document, named `name`. The source is not changed.
    @discardableResult
    func extract(name: String, display: Bool = true) -> PDFoundryDocument? {
        guard requireSelection(), let document = model.document else { return nil }
        model.syncFields()
        do {
            let extracted = try PDFOperations.extract(selectedIndexes, from: document)
            return try MacDocuments.openUntitled(extracted, name: name, display: display)
        } catch {
            notice = error.localizedDescription
            return nil
        }
    }
}

// MARK: - Organizer sheet

/// The page organizer, a sheet on the document window: a grid of pages to rotate, duplicate, extract, crop, delete,
/// add a blank page to and reorder by dragging. Click selects; ⌘-click and ⇧-click add, ⌘A selects all. Every
/// change is one Undo step (⌘Z here, or in the window afterwards).
struct OrganizerView: View {
    let model: ReaderModel
    var documentName: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var state: OrganizerState
    @State private var cropTarget: CropTarget?
    @State private var dropTarget: Int?

    private struct CropTarget: Identifiable {
        let index: Int
        var id: Int { index }
    }

    init(model: ReaderModel, documentName: String? = nil) {
        self.model = model
        self.documentName = documentName ?? model.title
        _state = State(initialValue: OrganizerState(model: model))
    }

    /// What a dragged page carries: this organizer's own prefix and the page number, so a page dragged in from
    /// another document's organizer (or any other text) is not taken for one of these pages.
    private var dragPrefix: String { "pdfoundry-page:\(ObjectIdentifier(model).hashValue):" }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 22)], spacing: 22) {
                    ForEach(Array(state.pages.enumerated()), id: \.element) { index, page in
                        cell(page, index: index)
                    }
                }
                .padding(20)
            }
            .background(Color(nsColor: .underPageBackgroundColor))
            // A click between the pages clears the selection.
            .onTapGesture { state.deselectAll() }
            Divider()
            actions
        }
        .frame(minWidth: 680, idealWidth: 820, minHeight: 480, idealHeight: 620)
        .sheet(item: $cropTarget) { target in
            CropView(model: model, pageIndex: target.index, selected: state.selectedIndexes) {
                state.cropped()
            }
        }
    }

    private var header: some View {
        HStack {
            Text(state.selection.isEmpty ? "Pages" : "\(state.selection.count) Selected")
                .font(.headline)
            Text(state.notice ?? "Click to select, ⌘-click or ⇧-click to add. Drag pages to move them.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") { state.undo() }
                .keyboardShortcut("z")
                .disabled(!model.canUndo)
                .help("Undo")
            Button("Redo", systemImage: "arrow.uturn.forward") { state.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo)
                .help("Redo")
            // ⌘A, with nothing to show for it.
            Button("Select All") { state.selectAll() }
                .keyboardShortcut("a")
                .opacity(0)
                .frame(width: 0)
                .accessibilityHidden(true)
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var actions: some View {
        HStack(spacing: 6) {
            Button("Rotate Left", systemImage: "rotate.left") { state.rotate(by: -90) }
                .help("Rotate the selected pages left")
            Button("Rotate Right", systemImage: "rotate.right") { state.rotate(by: 90) }
                .help("Rotate the selected pages right")
            Button("Crop…", systemImage: "crop") {
                guard let first = state.selectedIndexes.first else {
                    state.notice = "Select one or more pages first."
                    return
                }
                cropTarget = CropTarget(index: first)
            }
            .help("Crop the selected pages")
            Button("Duplicate", systemImage: "plus.square.on.square") { state.duplicate() }
                .help("Add a copy of each selected page after it")
            Button("Extract", systemImage: "arrow.up.doc") {
                state.extract(name: documentName + " (pages)")
            }
            .help("Open the selected pages as a new document")
            Button("Add Blank Page", systemImage: "doc.badge.plus") { state.addBlankPage() }
                .help("Add a blank page after the selection")
            Button("Delete", systemImage: "trash", role: .destructive) { state.delete() }
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(!state.canDelete)
                .help("Delete the selected pages")
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .disabled(model.leaveRequest != nil)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func cell(_ page: PDFPage, index: Int) -> some View {
        let selected = state.isSelected(page)
        return VStack(spacing: 6) {
            OrganizerThumbnail(page: page, version: state.version)
                .frame(height: 200)
                .padding(4)
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(selected ? Color.accentColor.opacity(0.22) : Color.clear)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(dropTarget == index ? Color.accentColor : Color.clear, lineWidth: 2)
                }
                .overlay(alignment: .topTrailing) { if selected { SelectedBadge() } }
            Text("\(index + 1)")
                .font(.caption.weight(.medium).monospacedDigit())
                .padding(.horizontal, 7)
                .padding(.vertical, 1)
                .foregroundStyle(selected ? Color.white : .secondary)
                .background(Capsule().fill(selected ? Color.accentColor : Color.clear))
        }
        .contentShape(.rect)
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            state.click(index, command: flags.contains(.command), shift: flags.contains(.shift))
        }
        .draggable(dragPrefix + "\(index)") {
            OrganizerThumbnail(page: page, version: state.version)
                .frame(width: 90, height: 120)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let item = items.first, item.hasPrefix(dragPrefix),
                  let dragged = Int(item.dropFirst(dragPrefix.count)) else { return false }
            var moved = false
            withAnimation(reduceMotion ? nil : .snappy) { moved = state.drop(dragged: dragged, onto: index) }
            return moved
        } isTargeted: { targeted in
            if targeted { dropTarget = index } else if dropTarget == index { dropTarget = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(index + 1)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { state.click(index, command: true) }
    }
}

/// A page as it shows (rotation and crop applied), drawn again when `version` changes.
private struct OrganizerThumbnail: View {
    let page: PDFPage
    let version: Int
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Color.white.aspectRatio(0.77, contentMode: .fit)
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
        .task(id: "\(ObjectIdentifier(page).hashValue)-\(version)") {
            image = page.thumbnail(of: CGSize(width: 360, height: 400), for: .cropBox)
        }
    }
}

/// A checkmark on a selected page, so a selection never shows by colour alone (Increase Contrast, Differentiate
/// Without Color). VoiceOver hears the selection from the cell itself.
struct SelectedBadge: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, Color.accentColor)
            .font(.title3)
            .padding(6)
            .accessibilityHidden(true)
    }
}
