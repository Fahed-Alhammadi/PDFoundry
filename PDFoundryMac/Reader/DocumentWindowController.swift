import AppKit
import CryptoKit
import SwiftUI

/// One document window: a sidebar (pages, contents, search results) beside the page, under a toolbar.
///
/// The title, the "Edited" mark and the title menu (Rename, Move To, Revert To) come from NSDocument, which uses the
/// document's `displayName` (it follows the file when it is renamed or moved). Windows open as tabs when the
/// system setting "Prefer tabs when opening documents" says so; each document's window size and place are remembered.
final class DocumentWindowController: NSWindowController, NSWindowDelegate {
    let state = ReaderWindowState()
    private weak var pdfDocument: PDFoundryDocument?
    private var toolbarController: ReaderToolbar!
    private let splitController = NSSplitViewController()
    private var sidebarItem: NSSplitViewItem!

    init(document: PDFoundryDocument) {
        pdfDocument = document
        let window = DocumentWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .automatic
        window.tabbingIdentifier = "PDFoundry document"
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 560, height: 400)
        window.delegate = self

        state.model = document.model
        state.showSidebar = { [weak self] in self?.setSidebar(visible: true) }
        state.resolveLeave = { [weak document] proceed in document?.resolveLeave(proceed: proceed) }
        state.redactionApplier = { [weak document] in
            guard let document else { return .cancelled }
            let outcome = await document.applyRedactionsRemovingVersions()
            if case .failed(let message) = outcome { document.model?.errorMessage = message }
            return outcome
        }
        state.protector = { [weak document] password, window in
            guard let document else { return nil }
            if case .failed(let message) = await document.protectRemovingVersions(password: password, warningOn: window) {
                return message
            }
            return nil
        }
        state.documentName = { [weak document] in
            guard let document else { return "Untitled" }
            return document.fileURL?.deletingPathExtension().lastPathComponent ?? document.displayName
        }

        let sidebar = NSHostingController(rootView: ReaderSidebar(state: state))
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 170
        sidebarItem.maximumThickness = 320
        sidebarItem.canCollapse = true
        let content = NSHostingController(rootView: ReaderWindowView(state: state))
        content.sizingOptions = []
        sidebar.sizingOptions = []
        splitController.addSplitViewItem(sidebarItem)
        splitController.addSplitViewItem(NSSplitViewItem(viewController: content))
        splitController.splitView.autosaveName = "PDFoundry document sidebar"
        window.contentViewController = splitController
        window.setContentSize(NSSize(width: 1040, height: 780))

        toolbarController = ReaderToolbar(controller: self)
        window.toolbar = toolbarController.toolbar

        if let url = document.fileURL {
            let name = Self.frameName(for: url)
            if window.setFrameUsingName(name) {
                shouldCascadeWindows = false
            } else {
                window.center()
            }
            windowFrameAutosaveName = name
        } else {
            window.center()
        }

        document.modelDidChange = { [weak self] in self?.modelChanged() }
        document.contentDidChange = { [weak self] in self?.state.contentTick &+= 1 }
        refreshToolbar()
        observeModel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The name the window's frame is kept under: one per file, without the file's path in the preferences.
    static func frameName(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))
        return "Document " + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The document read the file again (Revert To, a version): the window shows the new model.
    private func modelChanged() {
        state.model = pdfDocument?.model
        state.search("")
        toolbarController.searchField?.stringValue = ""
        refreshToolbar()
        observeModel()
    }

    // MARK: Toolbar state

    func toolbarItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        toolbarController.item(identifier)
    }

    /// Sets every toolbar item's state from the model.
    func refreshToolbar() {
        let model = state.model
        let editable = !state.isReadOnly && model?.document != nil
        let toolMode = model?.toolMode ?? .none
        toolbarController.set(ReaderToolbar.markup, enabled: editable, on: toolMode == .markup || toolMode == .redact)
        toolbarController.set(ReaderToolbar.fillSign, enabled: editable, on: toolMode == .fillSign)
        toolbarController.set(ReaderToolbar.pages, enabled: editable)
        // Document Info (Task 11) is not built yet.
        toolbarController.set(ReaderToolbar.info, enabled: false)
        toolbarController.set(ReaderToolbar.undo, enabled: editable && (model?.canUndo ?? false))
        toolbarController.set(ReaderToolbar.redo, enabled: editable && (model?.canRedo ?? false))
        toolbarController.set(ReaderToolbar.sidebar, enabled: true)
        toolbarController.set(ReaderToolbar.find, enabled: model?.document != nil)
    }

    private func observeModel() {
        guard let model = state.model else { return }
        withObservationTracking {
            _ = model.toolMode
            _ = model.canUndo
            _ = model.canRedo
            _ = model.document
            _ = model.mode
        } onChange: { [weak self, weak model] in
            Task { @MainActor in
                // A replaced model has its own observation.
                guard let self, let model, self.state.model === model else { return }
                self.refreshToolbar()
                self.observeModel()
            }
        }
    }

    // MARK: Actions

    @objc func toggleReaderSidebar(_ sender: Any?) {
        setSidebar(visible: sidebarItem.isCollapsed)
    }

    func setSidebar(visible: Bool) {
        guard sidebarItem.isCollapsed == visible else { return }
        sidebarItem.animator().isCollapsed = !visible
    }

    @objc func toggleMarkup(_ sender: Any?) {
        guard let model = state.model, !state.isReadOnly else { return }
        if model.toolMode == .markup || model.toolMode == .redact {
            model.cancelMode()
            // With redaction boxes waiting, this asks first (the window shows the question).
            model.closeToolMode()
        } else {
            model.cancelMode()
            model.toolMode = .markup
        }
        refreshToolbar()
    }

    @objc func toggleFillSign(_ sender: Any?) {
        guard let model = state.model, !state.isReadOnly else { return }
        model.cancelMode()
        model.toolMode = model.toolMode == .fillSign ? .none : .fillSign
        refreshToolbar()
    }

    /// Pages (toolbar, ⇧⌘P): the page organizer sheet. With redaction boxes waiting, the window asks first.
    @objc func organizePages(_ sender: Any?) {
        guard !state.isReadOnly else { return }
        state.model?.cancelMode()
        state.openOrganizer()
    }

    @objc func showDocumentInfo(_ sender: Any?) {}

    /// Protect with Password… can be chosen: the document can be changed and has no password yet.
    var canProtect: Bool {
        guard let model = state.model, model.document != nil else { return false }
        return model.canEdit && !model.isProtected
    }

    /// Remove Password can be chosen: the document can be changed and has a password.
    var canRemovePassword: Bool {
        guard let model = state.model, model.document != nil else { return false }
        return model.canEdit && model.isProtected
    }

    /// Protect with Password…: the sheet with the password twice (for the menu bar). With redaction boxes waiting,
    /// asks about them first, as Remove Password does.
    @objc func protectDocument(_ sender: Any?) {
        guard canProtect, let model = state.model else { return }
        model.cancelMode()
        if model.askAboutRedactions(before: .protect) { return }
        state.showProtect = true
    }

    /// Remove Password: asks first (and, with redaction boxes waiting, about them before that).
    @objc func removeDocumentPassword(_ sender: Any?) {
        guard canRemovePassword, let model = state.model else { return }
        model.cancelMode()
        if model.askAboutRedactions(before: .removePassword) { return }
        state.askToRemovePassword = true
    }

    @objc func undoEdit(_ sender: Any?) {
        guard !state.isReadOnly else { return }
        state.undo()
    }

    @objc func redoEdit(_ sender: Any?) {
        guard !state.isReadOnly else { return }
        state.redo()
    }

    /// Puts the cursor in the toolbar's search field.
    @objc func focusSearch(_ sender: Any?) {
        guard let field = toolbarController.searchField else { return }
        window?.makeFirstResponder(field)
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        state.model?.syncFields()
    }
}

/// The document window. Until the menu bar is built (it will carry these), it answers ⌥⌘S (sidebar), ⌘F (find) and
/// ⇧⌘P (page organizer),
/// and sends Undo and Redo to the reader (the document has no undo manager of its own).
final class DocumentWindow: NSWindow {
    private var readerController: DocumentWindowController? { windowController as? DocumentWindowController }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == [.command, .option], key == "s" {
            readerController?.toggleReaderSidebar(nil)
            return true
        }
        if flags == [.command, .shift], key == "p" {
            readerController?.organizePages(nil)
            return true
        }
        if flags == [.command], key == "f" {
            readerController?.focusSearch(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func undo(_ sender: Any?) {
        readerController?.undoEdit(sender)
    }

    @objc func redo(_ sender: Any?) {
        readerController?.redoEdit(sender)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undo(_:)) {
            return readerController?.toolbarItem(ReaderToolbar.undo)?.isEnabled ?? false
        }
        if item.action == #selector(redo(_:)) {
            return readerController?.toolbarItem(ReaderToolbar.redo)?.isEnabled ?? false
        }
        return super.validateUserInterfaceItem(item)
    }
}
