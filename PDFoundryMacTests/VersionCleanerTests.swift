import AppKit
import PDFKit
import Testing
@testable import PDFoundry

/// Answers the Versions warning from a script, and counts how often it was shown.
@MainActor
final class ScriptedVersionWarning: VersionWarning {
    let answer: Bool
    private(set) var asked = 0

    init(_ answer: Bool) {
        self.answer = answer
    }

    func confirmRemovingVersions(in window: NSWindow?) async -> Bool {
        asked += 1
        return answer
    }
}

/// Apply Redaction and Password-protect delete the file's older versions (they still hold what was hidden), after a
/// warning; Remove Password doesn't. Every test removes the versions it made.
@MainActor
@Suite(.serialized)
struct VersionCleanerTests {
    private let folder: URL
    private static let pdfType = "com.adobe.pdf"
    private static let word = "Quarterly"

    init() throws {
        folder = try MarkupFixture.folder("VersionCleanerTests")
    }

    // MARK: Helpers

    private func plainFile(_ name: String = "Report.pdf") throws -> URL {
        try MarkupFixture.write(MarkupFixture.textPDF(["\(Self.word) report"]), named: name, in: folder)
    }

    private func protectedFile(_ password: String) throws -> URL {
        let plain = try #require(PDFDocument(data: MarkupFixture.textPDF(["\(Self.word) report"])))
        let data = try #require(plain.dataRepresentation(options: PDFOperations.writeOptions(password: password)))
        return try MarkupFixture.write(data, named: "Secret.pdf", in: folder)
    }

    private func open(_ url: URL) throws -> PDFoundryDocument {
        try PDFoundryDocument(contentsOf: url, ofType: Self.pdfType)
    }

    private func versions(of url: URL) -> [NSFileVersion] {
        NSFileVersion.otherVersionsOfItem(at: url) ?? []
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<150 where !condition() {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Two edits, each saved with Save, so the file has older versions (stored in the background).
    private func makeVersions(of document: PDFoundryDocument, at url: URL) async throws {
        let model = try #require(document.model)
        let page = try #require(model.document?.page(at: 0))
        for index in 0..<2 {
            let note = PDFAnnotation(bounds: CGRect(x: 20 + index * 40, y: 20, width: 30, height: 30), forType: .square,
                                     withProperties: nil)
            page.addAnnotation(note)
            document.updateChangeCount(.changeDone)
            try await document.save(to: url, ofType: Self.pdfType, for: .saveOperation)
        }
        await waitUntil { !versions(of: url).isEmpty }
        #expect(!versions(of: url).isEmpty, "the file has older versions to start with")
    }

    /// A redaction box over the word on the first page.
    private func boxTheWord(in model: ReaderModel) throws {
        let page = try #require(model.document?.page(at: 0))
        let text = page.string ?? ""
        let range = try #require(text.range(of: Self.word))
        let bounds = try #require(page.selection(for: NSRange(range, in: text))).bounds(for: page)
        model.addRedaction(bounds.insetBy(dx: -2, dy: -2), page: 0)
    }

    private func text(at url: URL, password: String? = nil) throws -> String {
        let document = try #require(PDFDocument(url: url))
        if let password { #expect(document.unlock(withPassword: password)) }
        return document.string ?? ""
    }

    /// Versions are stored in the background: a version that would turn up late must not survive either.
    private func expectNoVersionsLater(of url: URL) async {
        #expect(versions(of: url).isEmpty)
        try? await Task.sleep(for: .milliseconds(600))
        #expect(versions(of: url).isEmpty, "no older version turns up after the save")
    }

    private func cleanUp(_ url: URL, _ document: PDFoundryDocument) {
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        document.close()
    }

    // MARK: VersionCleaner

    @Test func cleanerRemovesEveryOtherVersion() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { cleanUp(url, document) }
        try await makeVersions(of: document, at: url)
        try VersionCleaner.removeOlderVersions(of: url)
        #expect(versions(of: url).isEmpty)
        #expect(FileManager.default.fileExists(atPath: url.path), "the file itself stays")
    }

    @Test func cleanerWithoutVersionsDoesNothing() throws {
        let url = try plainFile()
        try VersionCleaner.removeOlderVersions(of: url)
        #expect(versions(of: url).isEmpty)
        #expect(try text(at: url).contains(Self.word))
    }

    // MARK: Redact

    @Test func redactionLeavesNoOlderVersions() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { cleanUp(url, document) }
        try await makeVersions(of: document, at: url)
        let warning = ScriptedVersionWarning(true)
        document.versionWarning = warning
        let model = try #require(document.model)
        try boxTheWord(in: model)

        let outcome = await document.applyRedactionsRemovingVersions()
        #expect(outcome == .done)
        #expect(warning.asked == 1)
        #expect(model.pendingRedactionCount == 0)
        #expect(!document.isDocumentEdited, "saved at once")
        #expect(!(try text(at: url)).contains(Self.word), "the file on disk is redacted")
        await expectNoVersionsLater(of: url)
        #expect(model.canUndo, "Undo still works while the window is open")
    }

    @Test func cancelKeepsVersions() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { cleanUp(url, document) }
        try await makeVersions(of: document, at: url)
        let before = versions(of: url).count
        let warning = ScriptedVersionWarning(false)
        document.versionWarning = warning
        let model = try #require(document.model)
        try boxTheWord(in: model)

        #expect(await document.applyRedactionsRemovingVersions() == .cancelled)
        #expect(await document.protectRemovingVersions(password: "secret") == .cancelled)
        #expect(warning.asked == 2)
        #expect(model.pendingRedactionCount == 1, "the boxes wait")
        #expect(!model.isProtected)
        #expect(!model.canUndo, "nothing changed")
        #expect(versions(of: url).count == before)
        #expect(try text(at: url).contains(Self.word))
        #expect(PDFDocument(url: url)?.isEncrypted == false)
    }

    // MARK: Protect

    @Test func protectLeavesNoOlderVersions() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { cleanUp(url, document) }
        try await makeVersions(of: document, at: url)
        let warning = ScriptedVersionWarning(true)
        document.versionWarning = warning

        #expect(await document.protectRemovingVersions(password: "secret") == .done)
        #expect(warning.asked == 1)
        #expect(document.model?.isProtected == true)
        #expect(!document.isDocumentEdited)
        let onDisk = try #require(PDFDocument(url: url))
        #expect(onDisk.isEncrypted)
        #expect(onDisk.isLocked)
        #expect(onDisk.unlock(withPassword: "secret"))
        await expectNoVersionsLater(of: url)

        // The document knows the new password: Revert To opens without asking.
        let prompt = ScriptedPasswords([])
        let real = PDFoundryDocument.passwordAsker
        PDFoundryDocument.passwordAsker = prompt
        defer { PDFoundryDocument.passwordAsker = real }
        try document.revert(toContentsOf: url, ofType: Self.pdfType)
        #expect(prompt.asked.isEmpty)
        #expect(document.model?.isProtected == true)
    }

    @Test func protectRefusesAProtectedDocument() async throws {
        let url = try protectedFile("old")
        let real = PDFoundryDocument.passwordAsker
        PDFoundryDocument.passwordAsker = ScriptedPasswords(["old"])
        defer { PDFoundryDocument.passwordAsker = real }
        let document = try open(url)
        defer { cleanUp(url, document) }
        let warning = ScriptedVersionWarning(true)
        document.versionWarning = warning
        if case .failed = await document.protectRemovingVersions(password: "new") {} else {
            Issue.record("an already protected document can't be protected again")
        }
        #expect(warning.asked == 0, "nothing to warn about")
    }

    @Test func removePasswordKeepsVersions() async throws {
        let url = try protectedFile("secret")
        let real = PDFoundryDocument.passwordAsker
        PDFoundryDocument.passwordAsker = ScriptedPasswords(["secret"])
        defer { PDFoundryDocument.passwordAsker = real }
        let document = try open(url)
        defer { cleanUp(url, document) }
        try await makeVersions(of: document, at: url)
        let before = versions(of: url).count
        let warning = ScriptedVersionWarning(true)
        document.versionWarning = warning
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        #expect(controller.canRemovePassword)
        #expect(!controller.canProtect)

        controller.removeDocumentPassword(nil)
        #expect(controller.state.askToRemovePassword, "Remove Password asks first")
        controller.state.removePassword()
        #expect(document.model?.isProtected == false)
        try await document.save(to: url, ofType: Self.pdfType, for: .saveOperation)
        #expect(PDFDocument(url: url)?.isEncrypted == false)
        #expect(warning.asked == 0, "no Versions warning")
        try? await Task.sleep(for: .milliseconds(300))
        #expect(versions(of: url).count >= before, "older versions stay")
    }

    // MARK: Untitled documents

    @Test func untitledDocumentNeedsNoWarning() async throws {
        let pdf = try #require(PDFDocument(data: MarkupFixture.textPDF(["\(Self.word) report"])))
        let document = try PDFoundryDocument(untitled: pdf, name: "Report (pages)")
        defer { document.close() }
        let warning = ScriptedVersionWarning(false)
        document.versionWarning = warning
        let model = try #require(document.model)
        try boxTheWord(in: model)

        #expect(await document.applyRedactionsRemovingVersions() == .done)
        #expect(model.pendingRedactionCount == 0)
        #expect(await document.protectRemovingVersions(password: "secret") == .done)
        #expect(model.isProtected)
        #expect(warning.asked == 0, "an untitled document has no versions")
        #expect(document.fileURL == nil)
        #expect(document.isDocumentEdited, "still to be saved")
    }

    // MARK: The window

    @Test func applyFromTheRedactRowRemovesVersions() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { cleanUp(url, document) }
        try await makeVersions(of: document, at: url)
        document.versionWarning = ScriptedVersionWarning(true)
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        let model = try #require(document.model)
        try boxTheWord(in: model)

        controller.state.applyRedactions()
        await waitUntil { versions(of: url).isEmpty && !document.isDocumentEdited }
        #expect(model.pendingRedactionCount == 0)
        #expect(!(try text(at: url)).contains(Self.word))
        await expectNoVersionsLater(of: url)
    }

    /// The close goes on only once the boxes are really applied: Cancel in the Versions warning keeps them, and the
    /// window stays open.
    @Test(arguments: [true, false])
    func closingWithApplyWaitsForTheWarning(_ confirms: Bool) async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { cleanUp(url, document) }
        try await makeVersions(of: document, at: url)
        document.versionWarning = ScriptedVersionWarning(confirms)
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        let model = try #require(document.model)
        try boxTheWord(in: model)
        let recorder = CloseRecorder()

        document.canClose(withDelegate: recorder, shouldClose: #selector(CloseRecorder.document(_:shouldClose:contextInfo:)),
                          contextInfo: nil)
        #expect(model.leaveRequest == .leaveDocument)
        controller.state.answerLeave(.apply)
        await waitUntil { !recorder.answers.isEmpty }
        #expect(recorder.answers == [confirms])
        if confirms {
            #expect(model.pendingRedactionCount == 0)
            #expect(versions(of: url).isEmpty)
            #expect(!(try text(at: url)).contains(Self.word))
        } else {
            #expect(model.pendingRedactionCount == 1, "the boxes stay")
            #expect(!versions(of: url).isEmpty)
        }
    }

    @Test func protectEntryPointsFollowTheDocument() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { cleanUp(url, document) }
        document.versionWarning = ScriptedVersionWarning(true)
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        #expect(controller.canProtect)
        #expect(!controller.canRemovePassword)
        controller.protectDocument(nil)
        #expect(controller.state.showProtect)

        let message = await controller.state.protect(password: "secret")
        #expect(message == nil)
        #expect(controller.canRemovePassword)
        #expect(!controller.canProtect)
    }
}
