import AppKit
import PDFKit

/// One open PDF on the Mac. NSDocument does the file work: it reads the file, autosaves in place, keeps Versions
/// (File › Revert To), follows the file when it is renamed or moved in Finder, notices changes made by other apps,
/// and offers Duplicate when the file can't be written. The reader model does the editing and never writes the file
/// itself (`.host`): each change marks the document edited, and a save writes `model.documentData()`.
final class PDFoundryDocument: NSDocument {
    /// Asks for the password of a protected file while it is opened. Tests put in their own answers.
    static var passwordAsker: any PasswordAsking = PasswordPrompt()

    /// The open document's model. Set by reading (and replaced when the document is reverted to the file or to a
    /// version), so it is nil only before the first read.
    ///
    /// `model.url` is the file as it was first read and does not follow a rename or move in Finder; the window
    /// title and any name made from the document use `fileURL` / `displayName`, which do.
    private(set) var model: ReaderModel?

    /// Called after a revert replaced `model`, so the window can show the new one.
    var modelDidChange: (() -> Void)?

    /// Called whenever the document's contents change (an edit, Undo, Redo), so the window can redraw thumbnails.
    var contentDidChange: (() -> Void)?

    /// A password handed from a document to its duplicate while the duplicate is read, so the copy of a protected
    /// file opens without asking again. Set only for the length of `duplicate()`.
    private static var handedPassword: String?

    /// The password the file was opened with, so a revert or a version opens without asking again. In memory only,
    /// for as long as the document is open.
    private var password: String?

    /// The file being read, for the password question: `fileURL` may not be set yet while the file is first read.
    nonisolated(unsafe) private var readingURL: URL?

    /// The PDF can't be changed: it has restrictions set by its owner (and opens without a password), or it was
    /// opened with a password that gives limited access. Editing controls are off; nothing marks it edited.
    var isReadOnlyPDF: Bool {
        !(model?.canEdit ?? false)
    }

    override init() {
        super.init()
        // The model keeps its own undo steps (Edit menu wired to them); NSDocument's undo manager stays unused.
        hasUndoManager = false
    }

    nonisolated override class var autosavesInPlace: Bool { true }

    // MARK: Reading

    nonisolated override func read(from url: URL, ofType typeName: String) throws {
        readingURL = url
        defer { readingURL = nil }
        try super.read(from: url, ofType: typeName)
    }

    /// Reads the PDF. A protected file is unlocked first: with the password used before (revert, versions), else
    /// by asking; a wrong password asks again, and Cancel throws `userCancelled` (no alert, nothing opened, nothing
    /// added to Open Recent).
    nonisolated override func read(from data: Data, ofType typeName: String) throws {
        // NSDocument reads on the main thread: `canConcurrentlyReadDocuments(ofType:)` is left false.
        try MainActor.assumeIsolated {
            try load(data)
        }
    }

    /// A new document made from `pdf` (Extract, Merge…), not saved anywhere yet: it is titled `name`, marked edited
    /// (closing it asks to save, ⌘S asks where), and has no file until the user saves it.
    convenience init(untitled pdf: PDFDocument, name: String) throws {
        guard let data = pdf.dataRepresentation() else { throw PDFoundryError.nothingToSave }
        try self.init(untitled: data, name: name, password: nil)
    }

    /// The same from a PDF's bytes. A protected PDF (a part or a compressed copy of a protected file) opens with
    /// `password`, without asking, and keeps it when it is saved.
    init(untitled data: Data, name: String, password: String?) throws {
        super.init()
        hasUndoManager = false
        untitledName = name
        fileType = "com.adobe.pdf"
        self.password = password
        try load(data)
        displayName = name
        updateChangeCount(.changeDone)
    }

    /// The name of a new document that has no file yet, for its model's title.
    private var untitledName: String?

    private func load(_ data: Data) throws {
        let fallback = (untitledName ?? "Untitled") + ".pdf"
        let url = fileURL ?? readingURL ?? URL(filePath: NSTemporaryDirectory()).appending(path: fallback)
        let name = url.lastPathComponent
        guard let document = PDFDocument(data: data) else { throw PDFoundryError.unreadable(name) }
        var unlockedWith: String?
        if document.isLocked {
            if let known = password ?? Self.handedPassword, document.unlock(withPassword: known) {
                unlockedWith = known
            } else {
                var wrong = false
                while unlockedWith == nil {
                    guard let entered = Self.passwordAsker.ask(for: name, wrong: wrong) else {
                        throw CocoaError(.userCancelled)
                    }
                    if !entered.isEmpty, document.unlock(withPassword: entered) {
                        unlockedWith = entered
                    } else {
                        wrong = true
                    }
                }
            }
        }
        password = unlockedWith
        // Weak: the model keeps `onEdit` for as long as it lives, and the document owns the model.
        // A step may report itself twice (fields taken just before a save); marking an edited document edited
        // again changes nothing.
        model = ReaderModel(document: document, url: url, password: unlockedWith, target: .host(onEdit: { [weak self] in
            self?.updateChangeCount(.changeDone)
        }))
        modelDidChange?()
    }

    // MARK: Writing

    /// The bytes the model produces: the document with every edit, re-encrypted with its password if it has one.
    /// A form field still being typed in is taken first, so a save never misses the last value typed.
    override func data(ofType typeName: String) throws -> Data {
        model?.syncFields()
        guard let data = model?.documentData() else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        contentDidChange?()
    }

    /// Duplicate (File menu, or Duplicate offered for a file that can't be written): the copy of a protected file is
    /// opened with the same password instead of asking for it again.
    override func duplicate() throws -> NSDocument {
        Self.handedPassword = password
        defer { Self.handedPassword = nil }
        return try super.duplicate()
    }

    // MARK: Hiding content for good (Redact, Protect)

    /// How Apply Redaction or Password-protect ended.
    enum HidingOutcome: Equatable {
        /// Done, the file saved and its older versions deleted (or, for a document with no file yet, done in the
        /// document only: it has no versions).
        case done
        /// Cancel in the Versions warning: nothing changed.
        case cancelled
        /// Not done, or done but not saved or the versions not deleted: what to tell the user.
        case failed(String)
    }

    /// Asks before older versions are deleted. Tests put in their own answer.
    var versionWarning: any VersionWarning = VersionWarningAlert()

    /// Deletes the older versions of the file at a URL (the presenter is this document). Tests put in one that fails.
    nonisolated(unsafe) var versionCleaner: @Sendable (URL, (any NSFilePresenter)?) throws -> Void = { url, presenter in
        try VersionCleaner.removeOlderVersions(of: url, presenter: presenter)
    }

    /// Apply Redaction: older versions of the file still show what the boxes cover, so after a warning
    /// (Continue / Cancel) the boxes are blacked out, the document is saved at once, and the older versions are
    /// deleted. Undo in the window still brings the pages back while it is open.
    ///
    /// The warning is shown on the document window. A question the user has just answered there (a SwiftUI alert
    /// still closing) is never used as the parent: a sheet on the window waits until that one has gone.
    func applyRedactionsRemovingVersions() async -> HidingOutcome {
        guard let model, model.canEdit, model.pendingRedactionCount > 0 else {
            return .failed("There are no redaction boxes to apply.")
        }
        return await hideRemovingVersions(warningOn: windowForSheet) {
            model.applyRedactions()
            return model.pendingRedactionCount == 0 ? nil : "The redactions couldn't be applied."
        }
    }

    /// Password-protect: older versions of the file can be opened without the password, so after a warning
    /// (Continue / Cancel) the document is protected, saved at once, and its older versions are deleted.
    /// Remove Password never deletes versions.
    ///
    /// `window`: where the warning goes. A sheet that asked for the password and stays open until this returns
    /// passes its own window (a second sheet on the document window would wait for it to close, and it never
    /// would). Nil: the document window.
    func protectRemovingVersions(password newPassword: String, warningOn window: NSWindow? = nil) async -> HidingOutcome {
        guard let model, model.canEdit else { return .failed("This document can't be changed.") }
        guard !model.isProtected else { return .failed("This document already has a password.") }
        guard !newPassword.isEmpty else { return .failed("Enter a password.") }
        return await hideRemovingVersions(warningOn: window ?? Self.warningParent(of: windowForSheet)) {
            guard model.protect(with: newPassword) else { return "The document couldn't be protected." }
            password = newPassword
            return nil
        }
    }

    /// Where the Protect warning goes when the caller didn't say: on top of the sheet the document window shows (the
    /// Protect sheet that asked, which stays open until this returns; a second sheet on the window itself would
    /// wait behind it, and the flow would hang), else on the window.
    static func warningParent(of window: NSWindow?) -> NSWindow? {
        window?.attachedSheet ?? window
    }

    /// Warns, runs `change` (which returns a message when it didn't work), saves and deletes the older versions.
    /// A document with no file yet has no versions: no warning, and it is saved when the user saves it.
    private func hideRemovingVersions(warningOn window: NSWindow?, _ change: () -> String?) async -> HidingOutcome {
        guard let url = fileURL else {
            return change().map(HidingOutcome.failed) ?? .done
        }
        guard await versionWarning.confirmRemovingVersions(in: window) else { return .cancelled }
        if let problem = change() { return .failed(problem) }
        do {
            try await save(to: url, ofType: fileType ?? "com.adobe.pdf", for: .saveOperation)
        } catch {
            return .failed("The document couldn't be saved, so its older versions were kept. \(error.localizedDescription)")
        }
        do {
            try await removeOlderVersionsAfterSaving(fallback: url)
        } catch {
            return .failed("The older versions of this file couldn't be deleted. \(error.localizedDescription)")
        }
        return .done
    }

    /// Deletes the older versions once the save is completely finished. A Save keeps the file as it was before
    /// as a new version, and NSDocument stores it after the save's completion handler has run but while it still
    /// holds the save's file access. A file access asked for now starts only after that one has ended, so the
    /// version from this save is always there by then and is deleted with the rest: ordered, not timed.
    private func removeOlderVersionsAfterSaving(fallback: URL) async throws {
        // The save may follow a rename; use where the file is now.
        let url = fileURL ?? fallback
        let cleaner = versionCleaner
        nonisolated(unsafe) let presenter: any NSFilePresenter = self
        let result: Result<Void, any Error> = await withCheckedContinuation { continuation in
            performAsynchronousFileAccess { @Sendable done in
                let result = Result { try cleaner(url, presenter) }
                done()
                continuation.resume(returning: result)
            }
        }
        try result.get()
    }

    // MARK: Tools that take a while

    /// Tools running on this document (Make Searchable, Compress…). Closing the document cancels them, so none
    /// finishes into a closed document.
    private var toolTasks: [UUID: () -> Void] = [:]

    /// The document was closed: no new tool starts.
    private(set) var isClosed = false

    /// Runs `work` as a task that closing the document cancels. Nil when the document is closed already.
    func runTool<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) -> Task<T, any Error>? {
        guard !isClosed else { return nil }
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            defer { self?.toolTasks[id] = nil }
            return try await work()
        }
        toolTasks[id] = { task.cancel() }
        return task
    }

    var hasRunningTools: Bool { !toolTasks.isEmpty }

    override func close() {
        isClosed = true
        let running = toolTasks.values
        toolTasks = [:]
        for cancel in running { cancel() }
        super.close()
    }

    // MARK: Waiting redaction boxes

    /// Redaction boxes are held in the model until applied; closing the window or reverting would lose them. As on
    /// iOS, the reader first asks Apply / Discard / Cancel (the window shows the model's `leaveRequest`), and the
    /// close or revert goes on only after Apply or Discard. Set while that question waits.
    private var leaveContinuation: ((Bool) -> Void)?

    /// The answer to the question: go on with the close or revert, or not.
    func resolveLeave(proceed: Bool) {
        let continuation = leaveContinuation
        leaveContinuation = nil
        continuation?(proceed)
    }

    /// Runs `then` at once, or, with redaction boxes waiting and a window to ask in, after the question. `request`
    /// is what the window asks about; `cancelled` runs if the user keeps the boxes.
    private func ask(before request: ReaderModel.LeaveRequest, cancelled: @escaping () -> Void = {}, then: @escaping () -> Void) {
        guard let model, !windowControllers.isEmpty else { return then() }
        let asks = request == .leaveDocument ? model.shouldAskBeforeLeaving() : model.askAboutRedactions(before: request)
        guard asks else { return then() }
        // A question already waiting is answered "no" first.
        resolveLeave(proceed: false)
        leaveContinuation = { proceed in proceed ? then() : cancelled() }
    }

    override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?,
                           contextInfo: UnsafeMutableRawPointer?) {
        let target = delegate as AnyObject
        ask(before: .leaveDocument, cancelled: { [weak self] in
            guard let self, let shouldCloseSelector else { return }
            Self.reply(to: target, selector: shouldCloseSelector, document: self, shouldClose: false, contextInfo: contextInfo)
        }, then: { [weak self] in
            self?.superCanClose(withDelegate: target, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
        })
    }

    private func superCanClose(withDelegate delegate: Any, shouldClose selector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        super.canClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo)
    }

    /// Calls `-document:shouldClose:contextInfo:` style callbacks, which take a BOOL (perform(_:with:) can't pass one).
    private static func reply(to target: AnyObject, selector: Selector, document: NSDocument, shouldClose: Bool,
                              contextInfo: UnsafeMutableRawPointer?) {
        typealias Callback = @convention(c) (AnyObject, Selector, NSDocument, ObjCBool, UnsafeMutableRawPointer?) -> Void
        guard target.responds(to: selector), let method = target.method(for: selector) else { return }
        unsafeBitCast(method, to: Callback.self)(target, selector, document, ObjCBool(shouldClose), contextInfo)
    }

    /// Redaction boxes wait in the document (not applied, not an edit yet).
    var hasWaitingRedactions: Bool {
        (model?.pendingRedactionCount ?? 0) > 0
    }

    /// Quit: asks Apply / Discard / Cancel in the window when redaction boxes wait, and says whether to go on.
    /// Goes on at once with no boxes (or no window to ask in).
    func askAboutWaitingRedactions(_ completion: @escaping (Bool) -> Void) {
        ask(before: .leaveDocument, cancelled: { completion(false) }, then: { completion(true) })
    }

    /// What Revert To does once the redaction question is answered; NSDocument's own revert unless a test sets it.
    var revertAfterQuestion: ((_ browse: Bool, _ sender: Any?) -> Void)?

    /// File › Revert To › Last Saved / Last Opened.
    override func revertToSaved(_ sender: Any?) {
        ask(before: .revert) { [weak self] in self?.goOnReverting(browse: false, sender: sender) }
    }

    /// File › Revert To › Browse All Versions.
    override func browseVersions(_ sender: Any?) {
        ask(before: .revert) { [weak self] in self?.goOnReverting(browse: true, sender: sender) }
    }

    private func goOnReverting(browse: Bool, sender: Any?) {
        if let revertAfterQuestion {
            revertAfterQuestion(browse, sender)
        } else if browse {
            super.browseVersions(sender)
        } else {
            super.revertToSaved(sender)
        }
    }

    // MARK: Menu items

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        // Print… is built in Task 11; until then NSDocument's default would only show an error.
        if item.action == #selector(printDocument(_:)) { return false }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: Windows

    override func makeWindowControllers() {
        addWindowController(DocumentWindowController(document: self))
    }
}
