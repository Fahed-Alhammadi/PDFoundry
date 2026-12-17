import AppKit
import PDFKit
import Testing
@testable import PDFoundry

/// Answers the password question from a script, and remembers how it was asked.
@MainActor
final class ScriptedPasswords: PasswordAsking {
    private var answers: [String?]
    private(set) var asked: [(name: String, wrong: Bool)] = []

    init(_ answers: [String?]) {
        self.answers = answers
    }

    func ask(for name: String, wrong: Bool) -> String? {
        asked.append((name, wrong))
        return answers.isEmpty ? nil : answers.removeFirst()
    }
}

/// The Mac's document: NSDocument reads the file, the reader model edits it, NSDocument writes it (autosave in place,
/// Versions). Serialized: the password tests swap the shared password prompt.
@MainActor
@Suite(.serialized)
struct DocumentTests {
    private let folder: URL
    private static let pdfType = "com.adobe.pdf"

    init() throws {
        folder = try MarkupFixture.folder("DocumentTests")
    }

    // MARK: Helpers

    private func plainFile(_ name: String = "Report.pdf") throws -> URL {
        try MarkupFixture.write(MarkupFixture.textPDF(["Quarterly report"]), named: name, in: folder)
    }

    /// A file protected with `password` as both open and owner password (as PDFoundry writes them).
    private func protectedFile(_ password: String, name: String = "Secret.pdf") throws -> URL {
        let plain = try #require(PDFDocument(data: MarkupFixture.textPDF(["Quarterly report"])))
        let data = try #require(plain.dataRepresentation(options: PDFOperations.writeOptions(password: password)))
        return try MarkupFixture.write(data, named: name, in: folder)
    }

    /// A file with restrictions only: it opens without a password, and its owner password is not known.
    private func restrictedFile() throws -> URL {
        let plain = try #require(PDFDocument(data: MarkupFixture.textPDF(["Quarterly report"])))
        let url = folder.appending(path: "Restricted.pdf")
        #expect(plain.write(to: url, withOptions: [
            .ownerPasswordOption: "owner", .userPasswordOption: "", .accessPermissionsOption: NSNumber(value: 0),
        ]))
        return url
    }

    private func open(_ url: URL) throws -> PDFoundryDocument {
        try PDFoundryDocument(contentsOf: url, ofType: Self.pdfType)
    }

    /// Highlights `word` on the first page through the model, in a real PDFView, as the reader does.
    @discardableResult
    private func highlight(_ word: String = "Quarterly", in document: PDFoundryDocument) throws -> PDFView {
        let model = try #require(document.model)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        view.autoScales = true
        view.document = model.document
        view.layoutSubtreeIfNeeded()
        model.pdfView = view
        let page = try #require(model.document?.page(at: 0))
        let text = page.string ?? ""
        let range = try #require(text.range(of: word))
        view.currentSelection = page.selection(for: NSRange(range, in: text))
        model.hasSelection = true
        model.markup(.highlight, color: .yellow)
        return view
    }

    private func highlights(in data: Data?, password: String? = nil) throws -> Int {
        let document = try #require(data.flatMap(PDFDocument.init(data:)))
        if let password { #expect(document.unlock(withPassword: password)) }
        return (0..<document.pageCount).reduce(0) { sum, index in
            sum + (document.page(at: index)?.annotations.filter { $0.type == "Highlight" }.count ?? 0)
        }
    }

    /// Waits for work NSDocument hands to the main queue (file presenter callbacks).
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Runs `body` with the password prompt replaced, and puts the real one back.
    private func withPasswords<T>(_ answers: ScriptedPasswords, _ body: () async throws -> T) async rethrows -> T {
        let real = PDFoundryDocument.passwordAsker
        PDFoundryDocument.passwordAsker = answers
        defer { PDFoundryDocument.passwordAsker = real }
        return try await body()
    }

    // MARK: Reading and writing

    @Test func documentSavesItself() {
        #expect(PDFoundryDocument.autosavesInPlace)
        #expect(PDFoundryDocument.preservesVersions)
        #expect(!PDFoundryDocument().hasUndoManager, "the model keeps its own undo steps")
    }

    @Test func readWriteRoundTrip() throws {
        let document = try open(try plainFile())
        defer { document.close() }
        try highlight(in: document)

        let data = try document.data(ofType: Self.pdfType)
        #expect(try highlights(in: data) == 1)
        // What autosave writes is the model's document: same pages, same marks (PDFKit's bytes differ per write).
        let fromModel = try #require(document.model?.documentData())
        #expect(PDFDocument(data: data)?.pageCount == PDFDocument(data: fromModel)?.pageCount)
        #expect(try highlights(in: fromModel) == 1)
    }

    @Test func editMarksDocumentEdited() throws {
        let document = try open(try plainFile())
        defer { document.close() }
        #expect(!document.isDocumentEdited)
        try highlight(in: document)
        #expect(document.isDocumentEdited)
    }

    @Test func undoAndRedoKeepTheDocumentEdited() throws {
        let document = try open(try plainFile())
        defer { document.close() }
        try highlight(in: document)
        let model = try #require(document.model)
        model.undo()
        #expect(document.isDocumentEdited)
        model.redo()
        #expect(document.isDocumentEdited)
        #expect(try highlights(in: try document.data(ofType: Self.pdfType)) == 1)
    }

    @Test func savedDocumentIsNoLongerEdited() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { document.close() }
        try highlight(in: document)
        try await document.save(to: url, ofType: Self.pdfType, for: .autosaveInPlaceOperation)
        #expect(!document.isDocumentEdited)
        #expect(try highlights(in: Data(contentsOf: url)) == 1)
    }

    /// Versions: an explicit Save keeps the file as it was before as a version (File › Revert To).
    @Test func saveKeepsTheEarlierVersion() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { document.close() }
        try highlight(in: document)
        try await document.save(to: url, ofType: Self.pdfType, for: .saveOperation)
        // NSDocument stores the version in the background.
        await waitUntil { !(NSFileVersion.otherVersionsOfItem(at: url) ?? []).isEmpty }
        let versions = NSFileVersion.otherVersionsOfItem(at: url) ?? []
        #expect(!versions.isEmpty)
        if let oldest = versions.first {
            #expect(try highlights(in: Data(contentsOf: oldest.url)) == 0, "the version holds the file before the edit")
        }
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
    }

    @Test func protectedDocumentReencrypts() async throws {
        let password = "open-me"
        let prompt = ScriptedPasswords([password])
        let document = try await withPasswords(prompt) { try open(try protectedFile(password)) }
        defer { document.close() }
        #expect(prompt.asked.map(\.wrong) == [false])
        #expect(prompt.asked.first?.name == "Secret.pdf")
        let model = try #require(document.model)
        #expect(model.isProtected)
        #expect(model.canEdit)
        #expect(!document.isReadOnlyPDF)

        try highlight(in: document)
        let data = try document.data(ofType: Self.pdfType)
        let reread = try #require(PDFDocument(data: data))
        #expect(reread.isEncrypted)
        #expect(reread.isLocked)
        #expect(reread.unlock(withPassword: password))
        #expect(try highlights(in: data, password: password) == 1)
    }

    @Test func restrictedDocumentIsReadOnly() async throws {
        let prompt = ScriptedPasswords([])
        let document = try await withPasswords(prompt) { try open(try restrictedFile()) }
        defer { document.close() }
        #expect(prompt.asked.isEmpty, "a file with restrictions only opens without asking")
        #expect(document.isReadOnlyPDF)
        #expect(document.model?.canEdit == false)
        try highlight(in: document)
        #expect(!document.isDocumentEdited, "nothing changes")
    }

    @Test func limitedAccessIsReadOnly() async throws {
        let plain = try #require(PDFDocument(data: MarkupFixture.textPDF(["Quarterly report"])))
        let url = folder.appending(path: "Limited.pdf")
        #expect(plain.write(to: url, withOptions: [
            .ownerPasswordOption: "owner", .userPasswordOption: "user", .accessPermissionsOption: NSNumber(value: 0),
        ]))
        let document = try await withPasswords(ScriptedPasswords(["user"])) { try open(url) }
        defer { document.close() }
        #expect(document.isReadOnlyPDF)
        #expect(document.model?.canEdit == false)
    }

    @Test func revertKeepsThePasswordWithoutAsking() async throws {
        let password = "open-me"
        let url = try protectedFile(password)
        let prompt = ScriptedPasswords([password])
        try await withPasswords(prompt) {
            let document = try open(url)
            defer { document.close() }
            try highlight(in: document)
            try document.revert(toContentsOf: url, ofType: Self.pdfType)
            #expect(prompt.asked.count == 1, "the password entered at opening is used again")
            #expect(document.model?.canEdit == true)
            #expect(try highlights(in: document.model?.documentData(), password: password) == 0)
        }
    }

    @Test func windowControllerIsMade() throws {
        let document = try open(try plainFile())
        document.makeWindowControllers()
        #expect(document.windowControllers.count == 1)
        document.close()
    }

    // MARK: Review focus 1: renamed, moved or deleted in Finder

    @Test func renamedFileIsFollowed() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { document.close() }
        try highlight(in: document)
        try await document.save(to: url, ofType: Self.pdfType, for: .autosaveInPlaceOperation)

        let moved = folder.appending(path: "Renamed.pdf")
        try FileManager.default.moveItem(at: url, to: moved)
        document.presentedItemDidMove(to: moved)
        await waitUntil { document.fileURL?.standardizedFileURL == moved.standardizedFileURL }

        #expect(document.fileURL?.standardizedFileURL == moved.standardizedFileURL)
        #expect(document.displayName.hasPrefix("Renamed"))
        try highlight(in: document)
        try await document.save(to: moved, ofType: Self.pdfType, for: .autosaveInPlaceOperation)
        #expect(try highlights(in: Data(contentsOf: moved)) == 2)
        #expect(!FileManager.default.fileExists(atPath: url.path), "nothing is written at the old place")
    }

    @Test func deletedFileKeepsItsEdits() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { document.close() }
        try highlight(in: document)
        try FileManager.default.removeItem(at: url)

        #expect(document.isDocumentEdited)
        #expect(try highlights(in: try document.data(ofType: Self.pdfType)) == 1, "the edits stay in the window")
    }

    // MARK: Review focus 2: changed by another app

    @Test func outsideChangeIsNotOverwritten() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { document.close() }
        try highlight(in: document)
        try await document.save(to: url, ofType: Self.pdfType, for: .autosaveInPlaceOperation)

        // Another app writes the file.
        let outside = MarkupFixture.textPDF(["Written elsewhere"])
        try outside.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        try highlight(in: document)

        var refusal: NSError?
        do {
            try await document.save(to: url, ofType: Self.pdfType, for: .autosaveInPlaceOperation)
        } catch {
            refusal = error as NSError
        }
        #expect(refusal != nil, "NSDocument refuses to autosave over a file changed elsewhere")
        // NSDocument's own question when the error is shown: Save Anyway (keeps the other version), Revert, Save As.
        #expect(refusal?.localizedRecoveryOptions?.contains("Revert") == true)
        #expect(try Data(contentsOf: url) == outside, "the other app's bytes are still on disk")
        #expect(document.isDocumentEdited)
        #expect(try highlights(in: try document.data(ofType: Self.pdfType)) == 2)
    }

    // MARK: Review focus 3: a place that can't be written

    @Test func unwritableLocationKeepsEdits() async throws {
        let locked = folder.appending(path: "ReadOnly")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["Quarterly report"]), named: "Report.pdf", in: locked)
        let before = try Data(contentsOf: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        }
        let document = try open(url)
        defer { document.close() }
        try highlight(in: document)

        var refusal: NSError?
        do {
            try await document.save(to: url, ofType: Self.pdfType, for: .autosaveInPlaceOperation)
        } catch {
            refusal = error as NSError
        }
        #expect(refusal != nil)
        #expect(refusal?.localizedRecoveryOptions?.contains("Duplicate") == true, "the user is offered Duplicate")
        #expect(document.isDocumentEdited)
        #expect(try highlights(in: document.model?.documentData()) == 1, "the model still has the edit")
        #expect(try Data(contentsOf: url) == before)
    }

    // MARK: Review focus 4: wrong password or Cancel

    @Test func wrongPasswordAsksAgain() async throws {
        let url = try protectedFile("right")
        let prompt = ScriptedPasswords(["wrong", "also wrong", "right"])
        let document = try await withPasswords(prompt) { try open(url) }
        defer { document.close() }
        #expect(prompt.asked.map(\.wrong) == [false, true, true])
        #expect(document.model?.canEdit == true)
    }

    @Test func cancelledPasswordOpensNothing() async throws {
        let url = try protectedFile("right")
        let prompt = ScriptedPasswords(["wrong", nil])
        let controller = NSDocumentController.shared
        #expect(controller.maximumRecentDocumentCount > 0, "recent files are kept, so the check below means something")
        let recentBefore = controller.recentDocumentURLs
        let openBefore = controller.documents.count

        await withPasswords(prompt) {
            do {
                _ = try await controller.openDocument(withContentsOf: url, display: false)
                Issue.record("the document must not open")
            } catch {
                #expect((error as? CocoaError)?.code == .userCancelled, "no error alert: \(error)")
            }
        }
        #expect(prompt.asked.map(\.wrong) == [false, true])
        #expect(controller.recentDocumentURLs == recentBefore)
        #expect(controller.documents.count == openBefore)
    }

    @Test func cancelledReadThrowsUserCancelled() async throws {
        let url = try protectedFile("right")
        await withPasswords(ScriptedPasswords([nil])) {
            #expect(throws: CocoaError(.userCancelled)) { try open(url) }
        }
    }
}
