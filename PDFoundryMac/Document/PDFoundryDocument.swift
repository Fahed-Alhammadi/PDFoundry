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

    private func load(_ data: Data) throws {
        let url = fileURL ?? readingURL ?? URL(filePath: NSTemporaryDirectory()).appending(path: "Untitled.pdf")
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

    // MARK: Windows

    override func makeWindowControllers() {
        addWindowController(DocumentWindowController(document: self))
    }
}
