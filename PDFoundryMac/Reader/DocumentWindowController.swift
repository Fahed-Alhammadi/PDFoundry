import AppKit
import CryptoKit
import PDFKit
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
        // Windows the tests open must not come back when the Debug app is launched.
        window.isRestorable = !AppDelegate.isTestHost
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
        state.passwordRemoved = { [weak document] in document?.forgetRemovedPassword() }
        state.protector = { [weak document] password, window in
            guard let document else { return nil }
            if case .failed(let message) = await document.protectRemovingVersions(password: password, warningOn: window) {
                return message
            }
            return nil
        }
        state.documentInfo = { [weak document] in document?.documentInfo }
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
        toolbarController.set(ReaderToolbar.info, enabled: model?.document != nil)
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
        // Slides open or shut, unless Reduce Motion is on.
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            sidebarItem.isCollapsed = !visible
        } else {
            sidebarItem.animator().isCollapsed = !visible
        }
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

    /// View › Document Info (⌘I) and the toolbar's Info: the sheet with the file's facts and its title, author,
    /// subject and keywords (read-only when the document can't be changed).
    @objc func showDocumentInfo(_ sender: Any?) {
        guard state.model?.document != nil else { return }
        state.model?.cancelMode()
        state.showInfo = true
    }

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

    /// The toolbar's and the Edit menu's Undo and Redo (the menu's go through `DocumentWindow`).
    @objc func undoEdit(_ sender: Any?) {
        guard canUndoEdit else { return }
        state.undo()
    }

    @objc func redoEdit(_ sender: Any?) {
        guard canRedoEdit else { return }
        state.redo()
    }

    var canUndoEdit: Bool { !state.isReadOnly && (state.model?.canUndo ?? false) }
    var canRedoEdit: Bool { !state.isReadOnly && (state.model?.canRedo ?? false) }

    /// Edit › Find › Find… (⌘F): puts the cursor in the toolbar's search field.
    /// A hidden toolbar is shown first, so the field can take the cursor.
    @objc func focusSearch(_ sender: Any?) {
        guard let field = toolbarController.searchField else { return }
        if let toolbar = window?.toolbar, !toolbar.isVisible { toolbar.isVisible = true }
        window?.makeFirstResponder(field)
    }

    /// Edit › Find › Find Next (⌘G) and Find Previous (⇧⌘G), wrapping around.
    @objc func findNextMatch(_ sender: Any?) {
        state.findNext(forward: true)
    }

    @objc func findPreviousMatch(_ sender: Any?) {
        state.findNext(forward: false)
    }

    /// Edit › Delete: removes the selected mark (as the Delete key does). Text being typed in answers it first.
    @objc func delete(_ sender: Any?) {
        guard let model = state.model, model.canEdit, model.selectedAnnotation != nil else { return }
        model.deleteSelectedAnnotation()
    }

    // MARK: View menu

    private var pdfView: PDFView? { state.model?.pdfView }

    @objc func zoomInDocument(_ sender: Any?) {
        pdfView?.zoomIn(sender)
    }

    @objc func zoomOutDocument(_ sender: Any?) {
        pdfView?.zoomOut(sender)
    }

    /// The page at 100%.
    @objc func actualSize(_ sender: Any?) {
        guard let pdfView else { return }
        pdfView.autoScales = false
        pdfView.scaleFactor = 1
    }

    /// The page as wide as the window (the window's starting zoom), and kept so as the window is resized.
    @objc func fitWidth(_ sender: Any?) {
        pdfView?.autoScales = true
    }

    @objc func showPagesInSidebar(_ sender: Any?) {
        state.sidebarTab = .pages
        setSidebar(visible: true)
    }

    @objc func showContentsInSidebar(_ sender: Any?) {
        state.sidebarTab = .contents
        setSidebar(visible: true)
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        state.model?.syncFields()
    }
}

// MARK: Menu items

extension DocumentWindowController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let model = state.model
        let hasDocument = model?.document != nil
        let editable = hasDocument && !state.isReadOnly
        switch menuItem.action {
        case #selector(toggleReaderSidebar(_:)):
            menuItem.title = sidebarItem.isCollapsed ? "Show Sidebar" : "Hide Sidebar"
            return true
        case #selector(showPagesInSidebar(_:)):
            menuItem.state = !sidebarItem.isCollapsed && state.sidebarTab == .pages ? .on : .off
            return hasDocument
        case #selector(showContentsInSidebar(_:)):
            menuItem.state = !sidebarItem.isCollapsed && state.sidebarTab == .contents ? .on : .off
            return hasDocument
        case #selector(focusSearch(_:)):
            return hasDocument && toolbarController.searchField != nil
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)):
            return !state.searchResults.isEmpty
        case #selector(zoomInDocument(_:)):
            return pdfView?.canZoomIn ?? false
        case #selector(zoomOutDocument(_:)):
            return pdfView?.canZoomOut ?? false
        case #selector(actualSize(_:)):
            return pdfView != nil
        case #selector(fitWidth(_:)):
            menuItem.state = pdfView?.autoScales == true ? .on : .off
            return pdfView != nil
        case #selector(organizePages(_:)), #selector(toggleMarkup(_:)), #selector(toggleFillSign(_:)):
            return editable
        case #selector(protectDocument(_:)):
            return canProtect
        case #selector(removeDocumentPassword(_:)):
            return canRemovePassword
        case #selector(delete(_:)):
            return editable && model?.selectedAnnotation != nil
        case #selector(undoEdit(_:)):
            return canUndoEdit
        case #selector(redoEdit(_:)):
            return canRedoEdit
        case #selector(showDocumentInfo(_:)):
            return hasDocument
        default:
            return true
        }
    }
}

// MARK: Continuity Camera (File › Import from iPhone)

extension DocumentWindowController: NSServicesMenuRequestor {
    /// Takes images and PDFs back from Continuity Camera; they open as a new untitled document.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if ContinuityImport.accepts(sendType: sendType, returnType: returnType) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func readSelection(from pasteboard: NSPasteboard) -> Bool {
        ContinuityImport.read(from: pasteboard)
    }
}

/// The document window. Edit › Undo and Redo (⌘Z, ⇧⌘Z) reach it as `undo:` and `redo:`: while text is being typed
/// in this window (the toolbar's search field, a form field on the page) they undo the typing, as everywhere on the
/// Mac; otherwise they go to the reader's model (the document has no undo manager of its own). Text in a sheet is
/// in the sheet's own window and never reaches here.
final class DocumentWindow: NSWindow {
    private var readerController: DocumentWindowController? { windowController as? DocumentWindowController }

    /// The undo manager of the text being edited, when the keyboard is in a text editor (a field editor or any
    /// other text view).
    private var textUndoManager: UndoManager?? {
        guard let text = firstResponder as? NSText else { return nil }
        return .some(text.undoManager)
    }

    @objc func undo(_ sender: Any?) {
        if let text = textUndoManager {
            if text?.canUndo == true { text?.undo() }
            return
        }
        readerController?.undoEdit(sender)
    }

    @objc func redo(_ sender: Any?) {
        if let text = textUndoManager {
            if text?.canRedo == true { text?.redo() }
            return
        }
        readerController?.redoEdit(sender)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let undoing = item.action == #selector(undo(_:))
        guard undoing || item.action == #selector(redo(_:)) else {
            return super.validateUserInterfaceItem(item)
        }
        let menuItem = item as? NSMenuItem
        if let text = textUndoManager {
            guard let manager = text else {
                menuItem?.title = undoing ? "Undo" : "Redo"
                return false
            }
            menuItem?.title = undoing ? manager.undoMenuItemTitle : manager.redoMenuItemTitle
            return undoing ? manager.canUndo : manager.canRedo
        }
        menuItem?.title = undoing ? "Undo" : "Redo"
        guard let readerController else { return false }
        return undoing ? readerController.canUndoEdit : readerController.canRedoEdit
    }
}
