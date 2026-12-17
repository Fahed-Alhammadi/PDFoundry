import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The Tools: the Tools menu (and File › New from Images…, File › Export as Images…) and the start window's Tools
/// grid run them through `run`. Where a tool's result goes (the spec's "Where tool results go"):
///
/// | Tool | Works on | Result |
/// |---|---|---|
/// | Redact, Make Searchable, Page Numbers, Watermark, Password-protect, Remove Password | the open document (from the start window: the chosen file, opened first) | in place: an edit, undoable and autosaved |
/// | Merge, Extract Pages, Create from Images, Compress | the open document's contents, or chosen files | a new untitled window |
/// | Split, Export as Images | the open document's contents, or a chosen file | new files in a chosen folder, never over existing ones |
///
/// The source file is never written by a tool that makes something new. Scan is File › Import from iPhone.
enum MacTools {
    // MARK: Seams (tests put in their own)

    /// The open panels the tools use.
    static var panels: any ToolPanels = OpenPanels()

    /// Shows a tool's sheet: on `document`'s window, else on the start window.
    static var present: (ToolSheet, PDFoundryDocument?) -> Void = { sheet, document in
        ToolSheetHost.present(sheet, for: document, on: hostWindow(for: document))
    }

    /// Tells the user why a tool can't go on.
    static var report: (String, PDFoundryDocument?) -> Void = { message, document in
        let alert = NSAlert()
        alert.messageText = "Couldn't Use the Tool"
        alert.informativeText = message
        if let window = hostWindow(for: document) {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    /// Opens a file chosen for an in-place tool in a document window (or finds its window). Nil: not opened.
    static var openDocument: (URL) async throws -> PDFoundryDocument? = { url in
        let (document, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        return document as? PDFoundryDocument
    }

    /// Asks for the password of a protected file chosen for a tool.
    static var passwordAsker: any PasswordAsking { PDFoundryDocument.passwordAsker }

    private static func hostWindow(for document: PDFoundryDocument?) -> NSWindow? {
        if let window = document?.windowForSheet { return window }
        return StartWindowController.shared.showStart()
    }

    // MARK: Entry point

    /// Whether `tool` can run now, with `document` in front (or none: the tool asks for files).
    static func isAvailable(_ tool: PDFTool, in document: PDFoundryDocument? = nil) -> Bool {
        switch tool {
        case .scan:
            // File › Import from iPhone on the Mac.
            return false
        case .photos, .merge:
            return true
        case .extract, .split, .compress, .exportImages:
            guard let document else { return true }
            return document.model?.document != nil
        case .protect:
            guard let document else { return true }
            guard let model = document.model else { return false }
            return model.canEdit && !model.isProtected
        case .redact, .makeSearchable, .pageNumbers, .watermark:
            guard let document else { return true }
            return document.model?.canEdit ?? false
        }
    }

    /// Runs `tool`: on `document` when it changes a document, else on its contents or on files the user picks.
    static func run(_ tool: PDFTool, from document: PDFoundryDocument?) {
        Task { await perform(tool, from: document) }
    }

    /// `run`, awaited (tests).
    static func perform(_ tool: PDFTool, from document: PDFoundryDocument?) async {
        guard isAvailable(tool, in: document) else { return }
        if let action = InPlaceTool(tool) {
            await runInPlace(action, on: document)
            return
        }
        switch tool {
        case .photos:
            let urls = await panels.chooseImages()
            guard !urls.isEmpty else { return }
            do {
                try createFromImages(urls)
            } catch {
                report(error.localizedDescription, document)
            }
        case .merge:
            var inputs: [ToolInput] = []
            if let document {
                // Waiting redaction boxes are applied or discarded first (or the tool stops).
                guard await document.askBeforeCopying() else { return }
                if let input = ToolInput(document: document) { inputs.append(input) }
            }
            if inputs.isEmpty {
                let urls = await panels.choosePDFs(title: tool.title, multiple: true)
                guard !urls.isEmpty else { return }
                let loaded = loadMergeInputs(urls)
                if !loaded.problems.isEmpty { report(loaded.problems.joined(separator: "\n"), document) }
                inputs = loaded.inputs
                guard !inputs.isEmpty else { return }
            }
            present(.merge(inputs), document)
        case .extract, .split, .compress, .exportImages:
            guard let input = await input(for: tool, from: document) else { return }
            switch tool {
            case .extract: present(.extract(input), document)
            case .split: present(.split(input), document)
            case .compress: present(.compress(input), document)
            default: present(.exportImages(input), document)
            }
        default:
            break
        }
    }

    /// The open document's contents, or one PDF the user picks (asking for its password). Nil: nothing to work on.
    private static func input(for tool: PDFTool, from document: PDFoundryDocument?) async -> ToolInput? {
        if let document {
            // Waiting redaction boxes are applied or discarded first (or the tool stops).
            guard await document.askBeforeCopying() else { return nil }
            guard let input = ToolInput(document: document) else {
                report("“\(document.displayName ?? "This document")” couldn't be read.", document)
                return nil
            }
            return input
        }
        guard let url = await panels.choosePDFs(title: tool.title, multiple: false).first else { return nil }
        do {
            return try ToolInput.load(url, asker: passwordAsker)
        } catch {
            report(error.localizedDescription, nil)
            return nil
        }
    }

    /// Reads files picked for Merge, and says why any couldn't be read. Merge refuses protected files itself (with
    /// a message), so no password is asked.
    static func loadMergeInputs(_ urls: [URL]) -> (inputs: [ToolInput], problems: [String]) {
        var inputs: [ToolInput] = []
        var problems: [String] = []
        for url in urls {
            do {
                inputs.append(try ToolInput.read(url))
            } catch {
                problems.append(error.localizedDescription)
            }
        }
        return (inputs, problems)
    }

    // MARK: In place

    /// A tool that changes the document it runs on.
    enum InPlaceTool: Equatable {
        case redact, makeSearchable, pageNumbers, watermark, protect, removePassword

        init?(_ tool: PDFTool) {
            switch tool {
            case .redact: self = .redact
            case .makeSearchable: self = .makeSearchable
            case .pageNumbers: self = .pageNumbers
            case .watermark: self = .watermark
            case .protect: self = .protect
            default: return nil
            }
        }

        var title: String {
            switch self {
            case .redact: "Redact"
            case .makeSearchable: "Make Searchable"
            case .pageNumbers: "Page Numbers"
            case .watermark: "Watermark"
            case .protect: "Password-protect"
            case .removePassword: "Remove Password"
            }
        }
    }

    /// Runs an in-place tool on `document`, or (from the start window) on a PDF the user picks, opened first in its
    /// own window. The change is an ordinary edit: undoable, and autosaved by the document.
    static func runInPlace(_ action: InPlaceTool, on document: PDFoundryDocument?) async {
        var target = document
        if target == nil {
            guard let url = await panels.choosePDFs(title: action.title, multiple: false).first else { return }
            do {
                target = try await openDocument(url)
            } catch let error as CocoaError where error.code == .userCancelled {
                return
            } catch {
                report(error.localizedDescription, nil)
                return
            }
        }
        guard let target, let model = target.model, model.document != nil else { return }
        let name = target.fileURL?.deletingPathExtension().lastPathComponent ?? target.displayName ?? "This document"
        guard model.canEdit else {
            report(PDFoundryError.limitedAccess(name).localizedDescription, target)
            return
        }
        let controller = target.windowControllers.lazy.compactMap { $0 as? DocumentWindowController }.first
        switch action {
        case .redact:
            model.cancelMode()
            model.beginRedaction()
            controller?.refreshToolbar()
        case .makeSearchable:
            model.cancelMode()
            present(.makeSearchable, target)
        case .pageNumbers:
            model.cancelMode()
            present(.pageNumbers, target)
        case .watermark:
            model.cancelMode()
            present(.watermark, target)
        case .protect:
            guard !model.isProtected else {
                report("“\(name)” already has a password. To change it, choose Tools › Remove Password, then protect it again.", target)
                return
            }
            controller?.protectDocument(nil)
        case .removePassword:
            guard model.isProtected else {
                report("“\(name)” has no password.", target)
                return
            }
            controller?.removeDocumentPassword(nil)
        }
    }

    // MARK: New documents

    /// Create from Images: one page per picture, as a new untitled document.
    @discardableResult
    static func createFromImages(_ urls: [URL], display: Bool = true) throws -> PDFoundryDocument {
        let images = urls.compactMap { url in FileAccess.with(url) { NSImage(contentsOf: url) } }
        guard !images.isEmpty else { throw PDFoundryError.nothingToSave }
        let document = try PDFOperations.document(from: images)
        return try MacDocuments.openUntitled(document, name: "Images \(Date.now.formatted(date: .abbreviated, time: .shortened))",
                                             display: display)
    }

    /// Merge: the inputs in order, as a new untitled "Merged Document". Protected inputs are refused.
    @discardableResult
    static func merge(_ inputs: [ToolInput], display: Bool = true) throws -> PDFoundryDocument {
        let merged = try PDFOperations.merge(inputs.map { (name: $0.name, data: Optional($0.data)) })
        return try MacDocuments.openUntitled(merged, name: "Merged Document", display: display)
    }

    /// Extract Pages: the chosen pages (zero-based, in document order) as a new untitled "<name> (pages)". A
    /// protected source keeps its password.
    @discardableResult
    static func extract(_ pages: [Int], from input: ToolInput, display: Bool = true) throws -> PDFoundryDocument {
        let source = try input.fullAccess()
        let extracted = try PDFOperations.extract(pages, from: source)
        let keep = source.isEncrypted ? input.password : nil
        guard let data = extracted.dataRepresentation(options: PDFOperations.writeOptions(password: keep)) else {
            throw PDFoundryError.writeFailed
        }
        return try MacDocuments.openUntitled(data, name: "\(input.name) (pages)", password: keep, display: display)
    }

    /// Compress: a smaller copy as a new untitled "<name> (compressed)", or nil when it wouldn't be smaller. A
    /// protected source keeps its password. Cancelled (the document it came from was closed): nothing opens.
    static func compress(_ input: ToolInput, level: Compress.Level, display: Bool = true) async throws -> PDFoundryDocument? {
        guard let smaller = try await Compress.run(data: input.data, password: input.password, level: level, name: input.name) else {
            return nil
        }
        try Task.checkCancellation()
        let keep = PDFDocument(data: smaller)?.isEncrypted == true ? input.password : nil
        return try MacDocuments.openUntitled(smaller, name: "\(input.name) (compressed)", password: keep, display: display)
    }

    // MARK: New files in a folder

    /// Split: one PDF per page list (zero-based), each keeping the source's password.
    static func splitParts(_ input: ToolInput, into parts: [[Int]]) throws -> [Data] {
        let source = try input.fullAccess()
        let keep = source.isEncrypted ? input.password : nil
        return try parts.map { pages in
            let part = try PDFOperations.extract(pages, from: source)
            guard let data = part.dataRepresentation(options: PDFOperations.writeOptions(password: keep)) else {
                throw PDFoundryError.writeFailed
            }
            return data
        }
    }

    /// Writes Split's parts into `folder` as "<base> (part 1).pdf", "(part 2)"…, never over an existing file
    /// ("<base> (part 1) 2.pdf" then). If one can't be written, the parts already written are removed.
    static func writeParts(_ parts: [Data], baseName: String, into folder: URL) throws -> [URL] {
        try FileAccess.with(folder) {
            var written: [URL] = []
            do {
                for (index, data) in parts.enumerated() {
                    written.append(try writeNew(data, base: FileNaming.splitPart(of: baseName, index: index),
                                                extension: "pdf", in: folder))
                }
            } catch {
                for url in written { try? FileManager.default.removeItem(at: url) }
                throw error
            }
            return written
        }
    }

    /// Split…: asks for a folder (a sheet on `window`), then writes the parts there. Nil: Cancel in the panel.
    /// Cancelling the task stops it: nothing is written after that.
    static func split(_ input: ToolInput, into parts: [[Int]], on window: NSWindow?) async throws -> [URL]? {
        guard let folder = await panels.chooseFolder(title: "Split PDF", message: "Choose where to save the parts.",
                                                     on: window) else { return nil }
        try Task.checkCancellation()
        let data = try splitParts(input, into: parts)
        try Task.checkCancellation()
        return try writeParts(data, baseName: input.name, into: folder)
    }

    /// Export…: asks for a folder (a sheet on `window`), then makes the pictures there. Nil: Cancel in the panel.
    /// Cancelling the task stops it: nothing is moved into the folder after that.
    static func exportImages(_ input: ToolInput, pages: [Int], png: Bool, dpi: CGFloat, on window: NSWindow?) async throws -> [URL]? {
        guard let folder = await panels.chooseFolder(title: "Export as Images", message: "Choose where to save the pictures.",
                                                     on: window) else { return nil }
        try Task.checkCancellation()
        return try await exportImages(input, pages: pages, png: png, dpi: dpi, into: folder)
    }

    /// Export as Images: the chosen pages (zero-based) as pictures in `folder`, named as on iOS ("<name> page 1.png"),
    /// never over an existing file ("<name> page 1 2.png" then).
    static func exportImages(_ input: ToolInput, pages: [Int], png: Bool, dpi: CGFloat, into folder: URL) async throws -> [URL] {
        guard let document = PDFDocument(data: input.data) else { throw PDFoundryError.unreadable(input.name) }
        if document.isLocked, let password = input.password { _ = document.unlock(withPassword: password) }
        guard !document.isLocked else { throw PDFoundryError.locked(input.name) }
        let made = try await ExportImages.run(document, pages: pages, png: png, dpi: dpi, baseName: input.name)
        defer { ExportImages.cleanUp(made) }
        try Task.checkCancellation()
        return try FileAccess.with(folder) {
            var written: [URL] = []
            do {
                for file in made {
                    written.append(try moveNew(file, in: folder))
                }
            } catch {
                for url in written { try? FileManager.default.removeItem(at: url) }
                throw error
            }
            return written
        }
    }

    /// Writes `data` to a free name in `folder`. A file that appears under the same name meanwhile is never
    /// replaced: the next free name is taken.
    private static func writeNew(_ data: Data, base: String, extension ext: String, in folder: URL) throws -> URL {
        for _ in 0..<100 {
            let url = FileNaming.freeURL(base: base, extension: ext, in: folder)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw PDFoundryError.writeFailed
    }

    /// Moves a made file into `folder` under a free name (moving never replaces a file).
    private static func moveNew(_ file: URL, in folder: URL) throws -> URL {
        let base = file.deletingPathExtension().lastPathComponent
        for _ in 0..<100 {
            let url = FileNaming.freeURL(base: base, extension: file.pathExtension, in: folder)
            do {
                try FileManager.default.moveItem(at: file, to: url)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw PDFoundryError.writeFailed
    }

    // MARK: Make Searchable

    /// Reads the pages without text and adds invisible text, as one Undo step, in a task that closing the document
    /// cancels: a closed document is never changed. Nil when the document can't be changed or is closed.
    static func makeSearchable(in document: PDFoundryDocument, progress: @escaping (Int, Int) -> Void) -> Task<Int, any Error>? {
        guard let model = document.model, model.canEdit else { return nil }
        return document.runTool {
            try await model.makeSearchable(progress: progress)
        }
    }
}

// MARK: Inputs

/// A PDF a tool reads: the open document's current contents (its edits included), or a file picked for the tool.
/// Tools that make something new only read it.
struct ToolInput {
    /// The name without ".pdf", for the new files' names.
    let name: String
    let data: Data
    /// The password it was opened with, if it is protected.
    let password: String?
    let pageCount: Int
    /// The open document it came from (tasks on it end when it closes).
    let owner: PDFoundryDocument?

    /// The open document's contents as they are now.
    init?(document: PDFoundryDocument) {
        guard let model = document.model, let pdf = model.document else { return nil }
        model.syncFields()
        guard let data = model.documentData() else { return nil }
        name = document.fileURL?.deletingPathExtension().lastPathComponent ?? document.displayName ?? "Untitled"
        self.data = data
        password = model.password
        pageCount = pdf.pageCount
        owner = document
    }

    init(name: String, data: Data, password: String?, pageCount: Int, owner: PDFoundryDocument? = nil) {
        self.name = name
        self.data = data
        self.password = password
        self.pageCount = pageCount
        self.owner = owner
    }

    /// Reads a picked file without asking for a password.
    static func read(_ url: URL) throws -> ToolInput {
        let name = url.deletingPathExtension().lastPathComponent
        let data: Data
        do {
            data = try FileAccess.with(url) { try Data(contentsOf: url) }
        } catch {
            throw PDFoundryError.unreadable(name)
        }
        guard let pdf = PDFDocument(data: data) else { throw PDFoundryError.unreadable(name) }
        return ToolInput(name: name, data: data, password: nil, pageCount: pdf.pageCount)
    }

    /// Reads a picked file, asking for its password when it is protected (a wrong one asks again). Nil: Cancel.
    static func load(_ url: URL, asker: any PasswordAsking) throws -> ToolInput? {
        let plain = try read(url)
        guard let pdf = PDFDocument(data: plain.data), pdf.isLocked else { return plain }
        var wrong = false
        while true {
            guard let entered = asker.ask(for: url.lastPathComponent, wrong: wrong) else { return nil }
            if !entered.isEmpty, pdf.unlock(withPassword: entered) {
                return ToolInput(name: plain.name, data: plain.data, password: entered, pageCount: pdf.pageCount)
            }
            wrong = true
        }
    }

    /// The PDF with full access (unlocked with its owner password). A file with restrictions only, or opened with a
    /// password that gives limited access, throws: its pages can't be copied.
    func fullAccess() throws -> PDFDocument {
        try PDFOperations.fullAccess(data, password: password, name: name)
    }
}

/// The sheets the tools show.
enum ToolSheet {
    case merge([ToolInput])
    case extract(ToolInput)
    case split(ToolInput)
    case compress(ToolInput)
    case exportImages(ToolInput)
    /// On the document passed along.
    case makeSearchable, pageNumbers, watermark

    var kind: String {
        switch self {
        case .merge: "merge"
        case .extract: "extract"
        case .split: "split"
        case .compress: "compress"
        case .exportImages: "exportImages"
        case .makeSearchable: "makeSearchable"
        case .pageNumbers: "pageNumbers"
        case .watermark: "watermark"
        }
    }
}

// MARK: Panels

/// The open panels the tools use. Tests answer with their own files.
@MainActor
protocol ToolPanels {
    /// PDFs to work on (one, or several for Merge). Empty: Cancel.
    func choosePDFs(title: String, multiple: Bool) async -> [URL]
    /// Pictures for Create from Images. Empty: Cancel.
    func chooseImages() async -> [URL]
    /// The folder for Split's parts or the exported pictures, as a sheet on `window` (the tool's sheet). Nil: Cancel.
    func chooseFolder(title: String, message: String, on window: NSWindow?) async -> URL?
}

/// The real panels. The sandbox gives the app access to what the user chooses for as long as it runs.
struct OpenPanels: ToolPanels {
    func choosePDFs(title: String, multiple: Bool) async -> [URL] {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = multiple ? "Choose the PDFs to use." : "Choose a PDF."
        panel.prompt = "Choose"
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = multiple
        panel.canChooseDirectories = false
        return await run(panel)
    }

    func chooseImages() async -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "Create from Images"
        panel.message = "Choose the pictures, one per page."
        panel.prompt = "Create"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        return await run(panel)
    }

    func chooseFolder(title: String, message: String, on window: NSWindow?) async -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = "Save Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        return await run(panel, on: window).first
    }

    /// Runs the panel as a sheet on `window` (so the tool's sheet waits for it), or on its own.
    private func run(_ panel: NSOpenPanel, on window: NSWindow? = nil) async -> [URL] {
        await withCheckedContinuation { continuation in
            let done: (NSApplication.ModalResponse) -> Void = { response in
                continuation.resume(returning: response == .OK ? panel.urls : [])
            }
            if let window {
                panel.beginSheetModal(for: window, completionHandler: done)
            } else {
                panel.begin(completionHandler: done)
            }
        }
    }
}
