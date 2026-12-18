import AppKit
import PDFKit
import SwiftUI

/// What one document window shows besides the page itself: which sidebar list, the search and its results, and the
/// questions the window asks. The model is the document's, replaced when the document is reverted.
@Observable
final class ReaderWindowState {
    var model: ReaderModel?

    /// The document can't be changed (restrictions, or limited access): editing is off and a notice says why.
    var isReadOnly: Bool { !(model?.canEdit ?? false) }

    enum SidebarTab: Hashable { case pages, contents, search }
    var sidebarTab = SidebarTab.pages

    /// The words searched for, and where they are.
    private(set) var searchQuery = ""
    private(set) var searchResults: [PDFSelection] = []
    /// The result shown last, for Find Next and Find Previous.
    private(set) var currentResult: Int?

    /// Goes up whenever the document's contents change, so thumbnails are drawn again.
    var contentTick = 0

    /// Text to add (Markup › Text, Fill & Sign › Text and Date): the prompt is showing while set, with this title.
    var textPrompt: String?
    var textPromptTitle = "Add Text"
    /// Fill & Sign › Signature or Initials: the signature sheet is showing while set.
    var signatureRequest: SignatureKind?
    /// Where saved signatures and initials live: the app's own unless a test gives its own.
    @ObservationIgnored var signatureLibraryOverride: SignatureLibrary?
    var signatureLibrary: SignatureLibrary { signatureLibraryOverride ?? .shared }
    var askToApplyRedactions = false

    /// Asks the window to show its sidebar (a search fills it).
    @ObservationIgnored var showSidebar: () -> Void = {}

    // MARK: Search

    /// Finds `query` in the document, lists the results in the sidebar and highlights them on the page. An empty
    /// query clears the search.
    func search(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchQuery = trimmed
        currentResult = nil
        guard !trimmed.isEmpty, let document = model?.document, !document.isLocked else {
            searchResults = []
            model?.pdfView?.highlightedSelections = nil
            if sidebarTab == .search { sidebarTab = .pages }
            return
        }
        searchResults = document.findString(trimmed, withOptions: [.caseInsensitive, .diacriticInsensitive])
        for result in searchResults { result.color = .findHighlightColor }
        model?.pdfView?.highlightedSelections = searchResults
        sidebarTab = .search
        showSidebar()
        if !searchResults.isEmpty { show(0) }
    }

    /// Shows result `index`: selected on its page and scrolled to.
    func show(_ index: Int) {
        guard searchResults.indices.contains(index), let pdfView = model?.pdfView else { return }
        currentResult = index
        let result = searchResults[index]
        pdfView.setCurrentSelection(result, animate: true)
        pdfView.go(to: result)
        model?.syncPage()
    }

    /// Find Next (forward) or Find Previous, wrapping around.
    func findNext(forward: Bool = true) {
        guard !searchResults.isEmpty else { return }
        let count = searchResults.count
        let next = currentResult.map { (($0 + (forward ? 1 : -1)) % count + count) % count } ?? 0
        show(next)
    }

    /// The text around a result, on one line.
    static func snippet(of result: PDFSelection) -> String {
        guard let around = result.copy() as? PDFSelection else { return result.string ?? "" }
        around.extend(atStart: 30)
        around.extend(atEnd: 50)
        let text = (around.string ?? result.string ?? "").components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
        return text
    }

    // MARK: Pages

    /// Shows page `index` in the page view.
    func go(toPage index: Int) {
        guard let model, let page = model.document?.page(at: index), let pdfView = model.pdfView else { return }
        pdfView.go(to: page)
        model.syncPage()
    }

    /// Drag reorder in the sidebar. With redaction boxes waiting, the reader asks first and the reorder is done
    /// once the boxes are applied or discarded.
    func movePages(from source: IndexSet, to destination: Int) {
        guard let model else { return }
        model.movePages(from: source, to: destination)
        if model.leaveRequest == .organizePages {
            pendingReorder = (source, destination)
            return
        }
        pendingReorder = nil
        contentTick &+= 1
        // The results' selections were made for the old order.
        if !searchQuery.isEmpty { search(searchQuery) }
    }

    /// A sidebar reorder waiting for the answer about redaction boxes.
    @ObservationIgnored private var pendingReorder: (source: IndexSet, destination: Int)?

    // MARK: Page organizer

    /// The page organizer sheet is showing.
    var showOrganizer = false
    /// The organizer was asked for while redaction boxes wait: it opens once they are applied or discarded.
    @ObservationIgnored private var organizerWaits = false
    /// The document's name as the window shows it (it follows a rename), for documents made from it (Extract).
    @ObservationIgnored var documentName: () -> String = { "Untitled" }

    /// Pages in the toolbar (⇧⌘P). With redaction boxes waiting, asks Apply / Discard / Cancel first, as on iOS.
    func openOrganizer() {
        guard let model, model.canEdit, model.document != nil else { return }
        if model.askAboutRedactions(before: .organizePages) {
            organizerWaits = true
            return
        }
        organizerWaits = false
        presentOrganizer()
    }

    /// The pages when the organizer opened, to tell on closing whether any were added, removed or moved.
    @ObservationIgnored private var pagesAtOrganizer: [ObjectIdentifier] = []

    private func presentOrganizer() {
        pagesAtOrganizer = pageList
        showOrganizer = true
    }

    /// The organizer closed: thumbnails are drawn again, and if pages were added, removed or moved, an active
    /// search is found again (the page shown stays).
    func organizerClosed() {
        contentTick &+= 1
        if pageList != pagesAtOrganizer { refreshSearch() }
        pagesAtOrganizer = []
    }

    /// Every page of the document, in order, by identity.
    var pageList: [ObjectIdentifier] {
        guard let document = model?.document else { return [] }
        return (0..<document.pageCount).compactMap { document.page(at: $0) }.map(ObjectIdentifier.init)
    }

    /// Finds the active search again after pages were added, removed, moved or replaced, so no result points at a
    /// page that is gone. Unlike `search`, it doesn't select a result or move the page view.
    func refreshSearch() {
        guard !searchQuery.isEmpty else { return }
        currentResult = nil
        guard let document = model?.document, !document.isLocked else {
            searchResults = []
            model?.pdfView?.highlightedSelections = nil
            return
        }
        searchResults = document.findString(searchQuery, withOptions: [.caseInsensitive, .diacriticInsensitive])
        for result in searchResults { result.color = .findHighlightColor }
        model?.pdfView?.highlightedSelections = searchResults
    }

    /// Undo or Redo from the window (Edit menu, toolbar). A step that changed the pages finds the search again.
    func undo() {
        afterPageChanges { model?.undo() }
    }

    func redo() {
        afterPageChanges { model?.redo() }
    }

    private func afterPageChanges(_ body: () -> Void) {
        let before = pageList
        body()
        contentTick &+= 1
        if pageList != before { refreshSearch() }
    }

    // MARK: Waiting redaction boxes

    enum LeaveAnswer { case apply, discard, cancel }

    /// Tells the document whether a close or a revert that waited for the redaction question may go on.
    @ObservationIgnored var resolveLeave: (Bool) -> Void = { _ in }

    /// The answer to "Apply the redactions?", asked before something that would lose or change the waiting boxes
    /// (as on iOS): Apply blacks them out, Discard drops them, and either way what was asked for then happens;
    /// Cancel keeps the boxes and stops it. Apply on a saved file first warns that older versions will be deleted,
    /// then saves and deletes them: what was asked for goes on only when all of that worked. Otherwise the window
    /// stays as it is and shows what went wrong.
    func answerLeave(_ answer: LeaveAnswer) {
        guard let model, let request = model.leaveRequest else { return }
        model.leaveRequest = nil
        let pagesBefore = pageList
        switch answer {
        case .apply:
            if let redactionApplier {
                Task {
                    let outcome = await redactionApplier()
                    finishLeave(request, answer: answer, model: model, pagesBefore: pagesBefore,
                                applied: outcome == .done)
                }
                return
            }
            model.applyRedactions()
        case .discard: model.discardRedactions()
        case .cancel: break
        }
        finishLeave(request, answer: answer, model: model, pagesBefore: pagesBefore)
    }

    /// `applied`: false when Apply was cancelled in the Versions warning or failed (not applied, not saved, or the
    /// older versions not deleted).
    private func finishLeave(_ request: ReaderModel.LeaveRequest, answer: LeaveAnswer, model: ReaderModel,
                             pagesBefore: [ObjectIdentifier], applied: Bool = true) {
        // Applied redactions replace pages and Undo/Redo may change them: the search is found again.
        defer {
            if pageList != pagesBefore { refreshSearch() }
            contentTick &+= 1
        }
        // An Apply that didn't fully work, or boxes still waiting, stop it, like Cancel: closing would take the
        // error message with the window, and a revert would drop the redaction.
        let goOn = answer != .cancel && applied && model.pendingRedactionCount == 0
        switch request {
        case .closeRedact:
            if goOn { model.toolMode = .none }
        // Undo or Redo right after Apply would only take the redactions back again.
        case .undo:
            if answer == .discard { model.undo() }
        case .redo:
            if answer == .discard { model.redo() }
        case .organizePages:
            let reorder = pendingReorder
            let organizer = organizerWaits
            pendingReorder = nil
            organizerWaits = false
            if goOn, let reorder { movePages(from: reorder.source, to: reorder.destination) }
            if goOn, organizer { presentOrganizer() }
        case .leaveDocument, .revert, .print, .share, .tool:
            resolveLeave(goOn)
        case .removePassword:
            if goOn { askToRemovePassword = true }
        case .protect:
            if goOn { showProtect = true }
        }
    }

    // MARK: Hiding content for good (Redact, Protect)

    /// Applies the waiting boxes the document's way (warning, save, older versions deleted), shows a problem
    /// itself, and says how it ended. Nil: the boxes are applied in the model only (no document, as in some tests).
    @ObservationIgnored var redactionApplier: (() async -> PDFoundryDocument.HidingOutcome)?

    /// Protects the document the document's way (warning on the given window, save, older versions deleted);
    /// returns a message when it didn't work. Nil: the model is protected directly.
    @ObservationIgnored var protector: ((String, NSWindow?) async -> String?)?

    /// Apply in the Redact row, after "Apply Redactions?".
    func applyRedactions() {
        guard let model, model.pendingRedactionCount > 0 else { return }
        let pagesBefore = pageList
        let finish = { [weak self] in
            guard let self else { return }
            if self.pageList != pagesBefore { self.refreshSearch() }
            self.contentTick &+= 1
        }
        if let redactionApplier {
            Task {
                _ = await redactionApplier()
                finish()
            }
        } else {
            model.applyRedactions()
            finish()
        }
    }

    /// The Protect sheet is showing.
    var showProtect = false
    /// "Remove the password?" is showing.
    var askToRemovePassword = false

    /// Protect in the sheet: nil when it worked or the warning was cancelled (the sheet closes), else what went wrong.
    /// `window`: the sheet's own window, which the Versions warning is shown on (the sheet stays open meanwhile).
    func protect(password: String, warningOn window: NSWindow? = nil) async -> String? {
        guard let model else { return "There is no document." }
        if let protector { return await protector(password, window) }
        return model.protect(with: password) ? nil : (model.errorMessage ?? "The document couldn't be protected.")
    }

    /// Remove Password (after its question): the document is saved without a password from now on. Older versions
    /// are kept.
    func removePassword() {
        askToRemovePassword = false
        if model?.removePassword() == true { passwordRemoved() }
        contentTick &+= 1
    }

    /// Tells the document the password is gone, so it doesn't keep the old one in memory.
    @ObservationIgnored var passwordRemoved: () -> Void = {}

    // MARK: Document Info

    /// The Document Info sheet (⌘I) is showing.
    var showInfo = false

    /// What the sheet shows: the document's information as the window names it (it follows a rename).
    @ObservationIgnored var documentInfo: () -> DocumentInfo? = { nil }

    /// Save in the sheet: the four entries, as one Undo step that marks the document edited (autosave saves it).
    /// Nothing happens when nothing changed or the document can't be changed.
    func saveInfo(_ editable: DocumentInfo.Editable) {
        model?.setInfo(editable)
    }
}

/// The sidebar: page thumbnails (drag to reorder), Contents (the document's outline) and search results.
struct ReaderSidebar: View {
    @Bindable var state: ReaderWindowState

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $state.sidebarTab) {
                Text("Pages").tag(ReaderWindowState.SidebarTab.pages)
                Text("Contents").tag(ReaderWindowState.SidebarTab.contents)
                if !state.searchQuery.isEmpty {
                    Text("Search").tag(ReaderWindowState.SidebarTab.search)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Sidebar")
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            if let model = state.model {
                switch state.sidebarTab {
                case .pages: PagesList(state: state, model: model)
                case .contents: ContentsList(model: model)
                case .search: SearchResultsList(state: state)
                }
            } else {
                Spacer()
            }
        }
        .frame(minWidth: 160)
    }

    /// What VoiceOver says for a page thumbnail.
    static func pageLabel(_ number: Int) -> String {
        "Page \(number)"
    }

    /// What VoiceOver says for a Contents entry: its title and, as on iOS, the page it goes to.
    static func contentsLabel(_ entry: ReaderModel.OutlineEntry) -> String {
        entry.pageIndex.map { "\(entry.label), page \($0 + 1)" } ?? entry.label
    }
}

/// Page thumbnails with their numbers. Click to go to a page; drag to reorder (when the document can be changed).
private struct PagesList: View {
    let state: ReaderWindowState
    let model: ReaderModel

    private struct Item: Identifiable {
        let index: Int
        let page: PDFPage
        var id: ObjectIdentifier { ObjectIdentifier(page) }
    }

    private var items: [Item] {
        _ = state.contentTick
        guard let document = model.document, !document.isLocked else { return [] }
        return (0..<model.pageCount).compactMap { index in document.page(at: index).map { Item(index: index, page: $0) } }
    }

    var body: some View {
        List(selection: Binding<ObjectIdentifier?>(
            get: { items.first { $0.index == model.pageIndex }?.id },
            set: { id in if let item = items.first(where: { $0.id == id }) { state.go(toPage: item.index) } }
        )) {
            ForEach(items) { item in
                Thumbnail(page: item.page, number: item.index + 1, tick: state.contentTick)
                    .tag(item.id)
            }
            .onMove { source, destination in
                guard model.canEdit else { return }
                state.movePages(from: source, to: destination)
            }
            .moveDisabled(!model.canEdit)
        }
        .listStyle(.sidebar)
        .accessibilityLabel("Pages")
    }
}

private struct Thumbnail: View {
    let page: PDFPage
    let number: Int
    let tick: Int
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Color(nsColor: .quaternaryLabelColor)
                }
            }
            .frame(maxWidth: 110, maxHeight: 140)
            .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
            Text("\(number)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ReaderSidebar.pageLabel(number))
        .task(id: "\(ObjectIdentifier(page).hashValue)-\(tick)") {
            image = page.thumbnail(of: CGSize(width: 220, height: 280), for: .cropBox)
        }
    }
}

/// The document's outline. Click an entry to go to it.
private struct ContentsList: View {
    let model: ReaderModel

    var body: some View {
        if model.outline.isEmpty {
            ContentUnavailableView("No Contents", systemImage: "list.bullet.indent",
                                   description: Text("This document has no table of contents."))
        } else {
            List(model.outline, children: \.children) { entry in
                Button {
                    model.go(to: entry)
                } label: {
                    HStack {
                        Text(entry.label)
                            .lineLimit(2)
                        Spacer(minLength: 8)
                        if let index = entry.pageIndex {
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(entry.page == nil)
                .accessibilityLabel(ReaderSidebar.contentsLabel(entry))
            }
            .listStyle(.sidebar)
        }
    }
}

/// Where the searched words are. Click a result to show it.
private struct SearchResultsList: View {
    let state: ReaderWindowState

    var body: some View {
        if state.searchResults.isEmpty {
            ContentUnavailableView.search(text: state.searchQuery)
        } else {
            List(selection: Binding<Int?>(get: { state.currentResult }, set: { if let index = $0 { state.show(index) } })) {
                Section("\(state.searchResults.count) found") {
                    ForEach(Array(state.searchResults.enumerated()), id: \.offset) { index, result in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pageTitle(of: result))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(ReaderWindowState.snippet(of: result))
                                .lineLimit(2)
                        }
                        .padding(.vertical, 2)
                        .accessibilityElement(children: .combine)
                        .tag(index)
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private func pageTitle(of result: PDFSelection) -> String {
        guard let page = result.pages.first, let index = state.model?.document?.index(for: page), index != NSNotFound else {
            return "Page"
        }
        return "Page \(index + 1)"
    }
}
