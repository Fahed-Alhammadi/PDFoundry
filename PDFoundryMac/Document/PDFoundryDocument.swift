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
    private(set) var password: String?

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
        if let pdf = model?.document, pdf.isEncrypted, !(model?.canEdit ?? false) {
            // Shared as these bytes: the open document can't be written again with its password.
            untitledSource = data
        }
        displayName = name
        updateChangeCount(.changeDone)
    }

    /// The bytes a read-only protected document with no file was made from (see `makeSharedCopy`).
    private var untitledSource: Data?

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
        guard let data = savedBytes() else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    /// What a save writes (and a shared copy holds): the model's bytes, with the document's information kept.
    private func savedBytes() -> Data? {
        guard let model, let data = model.documentData() else { return nil }
        return Self.keepingInfo(of: model.document, in: data, password: password)
    }

    /// PDFKit leaves out the document's information (title, author, subject, keywords) when it writes a PDF that
    /// was read without an information dictionary, so a Document Info change to such a file would be lost. Such
    /// bytes are read once more (now with a dictionary) and written again with the information. Bytes that already
    /// carry it are returned as they are. PDFKit gives an open document no way to gain the dictionary before the
    /// first write (setting `documentAttributes`, or the Quartz Title/Author write options, both tried), so the second
    /// write is unavoidable for such files; it happens only while the information is non-empty.
    static func keepingInfo(of document: PDFDocument?, in data: Data, password: String?) -> Data {
        guard let attributes = document?.documentAttributes else { return data }
        let wanted = DocumentInfo.Editable(attributes)
        guard wanted != DocumentInfo.Editable(), let written = PDFDocument(data: data) else { return data }
        var writtenPassword: String?
        if written.isEncrypted {
            guard let password, written.isLocked ? written.unlock(withPassword: password) : true else { return data }
            writtenPassword = password
        }
        let current = written.documentAttributes ?? [:]
        guard DocumentInfo.Editable(current) != wanted else { return data }
        // Reading back what PDFKit wrote loses checkbox and radio on-names (see `FormFields.repair`); they are put
        // back, as the reader does after every read, before the bytes are written again.
        FormFields.repair(written)
        written.documentAttributes = DocumentInfo.attributes(current, setting: wanted)
        return written.dataRepresentation(options: PDFOperations.writeOptions(password: writtenPassword)) ?? data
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

    /// Remove Password worked: the document forgets the old password too (a revert or a duplicate no longer uses it).
    func forgetRemovedPassword() {
        guard model?.password == nil else { return }
        password = nil
    }

    /// Set when Apply Redaction or Password-protect changed the document but its save, or the deletion of the older
    /// versions, failed: the change is kept, and the older versions are deleted after the next successful save.
    private(set) var versionsNeedRemoving = false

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
        // From here the change is in the document (and a later autosave writes it): its older versions must go,
        // now or after the next save that works.
        versionsNeedRemoving = true
        hidingSaveRunning = true
        defer { hidingSaveRunning = false }
        do {
            try await save(to: url, ofType: fileType ?? "com.adobe.pdf", for: .saveOperation)
        } catch {
            return .failed("The document couldn't be saved, so its older versions were kept for now. They will be "
                + "deleted after the next successful save. \(error.localizedDescription)")
        }
        do {
            try await removeOlderVersionsAfterSaving(fallback: url)
            versionsNeedRemoving = false
        } catch {
            return .failed("The older versions of this file couldn't be deleted. They will be deleted after the next "
                + "successful save. \(error.localizedDescription)")
        }
        return .done
    }

    /// Set while `hideRemovingVersions` saves and deletes the versions itself (and says how it went).
    private var hidingSaveRunning = false

    /// Every save. After one that worked and wrote the document's file, older versions still owed by an earlier
    /// Apply Redaction or Password-protect (`versionsNeedRemoving`) are deleted, in the same order as there: once
    /// this save's own file access has ended, so the version it kept is deleted too.
    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping ((any Error)?) -> Void) {
        super.save(to: url, ofType: typeName, for: saveOperation) { [weak self] error in
            completionHandler(error)
            guard error == nil, let self, self.versionsNeedRemoving, !self.hidingSaveRunning else { return }
            switch saveOperation {
            case .saveOperation, .saveAsOperation, .autosaveInPlaceOperation:
                Task { await self.removeOwedVersions(fallback: url) }
            default:
                // A copy saved elsewhere (Save To, autosave elsewhere) is not the document's file.
                break
            }
        }
    }

    /// Deletes the older versions owed since an earlier failure; a failure keeps them owed for the next save.
    private func removeOwedVersions(fallback url: URL) async {
        guard versionsNeedRemoving, !hidingSaveRunning, !cleanupRunning else { return }
        cleanupRunning = true
        defer { cleanupRunning = false }
        do {
            try await removeOlderVersionsAfterSaving(fallback: url)
            versionsNeedRemoving = false
        } catch {
            // Still owed: tried again after the next successful save.
        }
    }

    /// Set while `removeOwedVersions` runs, so two saves in a row don't run it twice at once.
    private var cleanupRunning = false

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
        // A redaction question still waiting is answered "no": what asked for it never goes on.
        resolveLeave(proceed: false)
        let running = toolTasks.values
        toolTasks = [:]
        for cancel in running { cancel() }
        removeSharedCopy()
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

    /// Before a tool copies the document (Merge, Extract Pages, Split, Compress, Export as Images): with redaction
    /// boxes waiting, asks Apply / Discard / Cancel, as Print and Share do, so no copy holds what a box covers. True:
    /// go on (no boxes, Discard, or Apply that fully worked). False: Cancel, an Apply that didn't fully work, or the
    /// document closed while asking.
    func askBeforeCopying() async -> Bool {
        await withCheckedContinuation { continuation in
            ask(before: .tool, cancelled: { continuation.resume(returning: false) },
                then: { continuation.resume(returning: true) })
        }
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

    // MARK: Print

    /// What Print… does once the redaction question is answered; NSDocument's own print flow unless a test sets it.
    var printAfterQuestion: ((_ sender: Any?) -> Void)?

    /// File › Print… (⌘P). With redaction boxes waiting, asks Apply / Discard / Cancel first, so nothing marked for
    /// redaction is printed before the boxes are applied. A form field still being typed in is taken first.
    override func printDocument(_ sender: Any?) {
        model?.syncFields()
        ask(before: .print) { [weak self] in
            guard let self else { return }
            if let printAfterQuestion { printAfterQuestion(sender) } else { superPrintDocument(sender) }
        }
    }

    private func superPrintDocument(_ sender: Any?) {
        super.printDocument(sender)
    }

    /// The open document as it is shown, marks and filled-in fields included, scaled to the paper and turned to fit
    /// it. Printing never writes a file, so a protected document is never written without its password.
    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        guard let pdf = model?.document, !pdf.isLocked else { throw CocoaError(.fileReadUnknown) }
        guard pdf.allowsPrinting else { throw OutputError.printingNotAllowed }
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary().addEntries(from: printSettings)
        guard let operation = pdf.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true) else {
            throw OutputError.printingNotAllowed
        }
        operation.jobTitle = displayName
        return operation
    }

    /// The document can be printed: it is open and its owner allows printing.
    var canPrint: Bool {
        guard let pdf = model?.document, !pdf.isLocked else { return false }
        return pdf.allowsPrinting
    }

    // MARK: Share

    /// What Share does once the redaction question is answered, with the file to share (the document's own file, or
    /// a copy for a document with no file yet). A test sets it; nil: the system share.
    var shareAfterQuestion: ((_ service: NSSharingService, _ file: URL) -> Void)?

    /// File › Share, and the toolbar's Share. With redaction boxes waiting, asks Apply / Discard / Cancel first.
    /// A saved document shares its file: NSDocument saves the latest edits into it first, so the bytes are the
    /// document as shown, with its password if it has one. A document with no file yet is shared as a copy named
    /// after the window, in the app's temporary folder; the user's folders get no file they didn't ask for.
    override func share(with sharingService: NSSharingService, completionHandler: ((Bool) -> Void)? = nil) {
        model?.syncFields()
        ask(before: .share, cancelled: { completionHandler?(false) }) { [weak self] in
            self?.goOnSharing(sharingService, completionHandler: completionHandler)
        }
    }

    private func goOnSharing(_ service: NSSharingService, completionHandler: ((Bool) -> Void)?) {
        if let fileURL {
            if let shareAfterQuestion { return shareAfterQuestion(service, fileURL) }
            superShare(with: service, completionHandler: completionHandler)
            return
        }
        let copy: URL
        do {
            copy = try makeSharedCopy()
        } catch {
            presentError(error)
            completionHandler?(false)
            return
        }
        if let shareAfterQuestion { return shareAfterQuestion(service, copy) }
        let watcher = ShareWatcher(previous: service.delegate) { [weak self] success in
            self?.shareWatcher = nil
            completionHandler?(success)
        }
        shareWatcher = watcher
        service.delegate = watcher
        service.perform(withItems: [copy])
    }

    private func superShare(with service: NSSharingService, completionHandler: ((Bool) -> Void)?) {
        super.share(with: service, completionHandler: completionHandler)
    }

    /// Keeps the delegate of a share in progress alive until it reports.
    private var shareWatcher: ShareWatcher?

    /// The folder of this document's last shared copy, removed by the next share and when the document closes.
    private var sharedCopyFolder: URL?

    /// Where shared copies of documents with no file go. Emptied when the app starts.
    nonisolated static var sharedCopiesFolder: URL {
        FileManager.default.temporaryDirectory.appending(path: "Shared Copies", directoryHint: .isDirectory)
    }

    /// Removes every shared copy left from an earlier run.
    nonisolated static func removeSharedCopies() {
        try? FileManager.default.removeItem(at: sharedCopiesFolder)
    }

    /// Writes the document's bytes as they are saved (with its password, if it has one) to a new temporary file
    /// named after the window. A read-only protected document is shared as the bytes it was opened from, never
    /// written again without its password.
    private func makeSharedCopy() throws -> URL {
        guard let model else { throw PDFoundryError.nothingToSave }
        let data: Data
        if let pdf = model.document, pdf.isEncrypted, !model.canEdit {
            guard let untitledSource else { throw PDFoundryError.nothingToSave }
            data = untitledSource
        } else {
            guard let bytes = savedBytes() else { throw PDFoundryError.nothingToSave }
            data = bytes
        }
        removeSharedCopy()
        let folder = Self.sharedCopiesFolder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: Self.shareFileName(for: displayName))
        try data.write(to: url, options: .withoutOverwriting)
        sharedCopyFolder = folder
        return url
    }

    private func removeSharedCopy() {
        if let sharedCopyFolder { try? FileManager.default.removeItem(at: sharedCopyFolder) }
        sharedCopyFolder = nil
    }

    /// A file name from the window's title: no slashes or colons, no leading dot, ".pdf" at the end.
    static func shareFileName(for title: String) -> String {
        var name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = "Untitled" }
        return name.lowercased().hasSuffix(".pdf") ? name : name + ".pdf"
    }

    // MARK: Document Info

    /// What Document Info shows: the file as the window names it now (it follows a rename or move), with its folder
    /// as a path. A document with no file yet is "Not saved" and has no size.
    var documentInfo: DocumentInfo? {
        guard let model else { return nil }
        guard let fileURL else {
            var info = DocumentInfo(url: model.url, document: model.document, savedSize: nil)
            info.fileName = displayName
            info.location = "Not saved"
            return info
        }
        let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        var info = DocumentInfo(url: fileURL, document: model.document, savedSize: size)
        info.location = Self.folderPath(of: fileURL)
        return info
    }

    /// The folder a file is in, as a path, with the home folder as "~".
    static func folderPath(of url: URL) -> String {
        let folder = url.deletingLastPathComponent().standardizedFileURL.path(percentEncoded: false)
        let trimmed = folder.count > 1 && folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        let home = realHome
        if trimmed == home { return "~" }
        if trimmed.hasPrefix(home + "/") { return "~" + trimmed.dropFirst(home.count) }
        return trimmed
    }

    /// The user's home folder. In the sandbox `NSHomeDirectory()` is the app's container, so it is read from the
    /// user database.
    static var realHome: String {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }

    // MARK: Menu items

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(printDocument(_:)) { return canPrint }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: Windows

    override func makeWindowControllers() {
        addWindowController(DocumentWindowController(document: self))
    }
}

/// Why a document couldn't be printed.
private enum OutputError: LocalizedError {
    case printingNotAllowed

    var errorDescription: String? {
        switch self {
        case .printingNotAllowed: "This document's owner doesn't allow printing."
        }
    }
}

/// The delegate of a share of a document with no file: reports how it ended, and passes every call on to the
/// delegate the service had before.
final class ShareWatcher: NSObject, NSSharingServiceDelegate {
    // Read by AppKit's message forwarding, which isn't main-actor isolated; set once, on the main thread.
    nonisolated(unsafe) private weak var previous: (any NSSharingServiceDelegate)?
    private var finish: ((Bool) -> Void)?

    init(previous: (any NSSharingServiceDelegate)?, finish: @escaping (Bool) -> Void) {
        self.previous = previous
        self.finish = finish
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        previous?.sharingService?(sharingService, didShareItems: items)
        done(true)
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        previous?.sharingService?(sharingService, didFailToShareItems: items, error: error)
        done(false)
    }

    // Every other delegate call (the window to share from, the anchor rect, the source frame…) goes to the earlier
    // delegate, as if this one weren't there.
    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (previous?.responds(to: selector) ?? false)
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        if let previous, previous.responds(to: selector) { return previous }
        return super.forwardingTarget(for: selector)
    }

    private func done(_ success: Bool) {
        let finish = finish
        self.finish = nil
        finish?(success)
    }
}
