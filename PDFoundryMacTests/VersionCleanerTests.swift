import AppKit
import PDFKit
import Testing
@testable import PDFoundry

/// Answers the Versions warning from a script, and counts how often it was shown.
@MainActor
final class ScriptedVersionWarning: VersionWarning {
    let answer: Bool
    private(set) var asked = 0
    /// The window each warning was to be shown on.
    private(set) var windows: [NSWindow?] = []

    init(_ answer: Bool) {
        self.answer = answer
    }

    func confirmRemovingVersions(in window: NSWindow?) async -> Bool {
        asked += 1
        windows.append(window)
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

        #expect(document.password == "secret")
        controller.removeDocumentPassword(nil)
        #expect(controller.state.askToRemovePassword, "Remove Password asks first")
        controller.state.removePassword()
        #expect(document.model?.isProtected == false)
        #expect(document.password == nil, "the document forgets the removed password too")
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

    // MARK: Review fixes

    /// What failed in `closingStopsWhenApplyDoesNotFullyWork`.
    enum Failure: String, CaseIterable, Sendable { case save, cleanup }

    private struct CleanupRefused: LocalizedError {
        var errorDescription: String? { "Refused for the test." }
    }

    /// Apply in the close question saved nothing, or couldn't delete the older versions: the window stays open (the
    /// delegate hears no) and shows what went wrong.
    @Test(arguments: Failure.allCases)
    func closingStopsWhenApplyDoesNotFullyWork(_ failure: Failure) async throws {
        let locked = folder.appending(path: "Locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["\(Self.word) report"]), named: "Report.pdf", in: locked)
        let document = try open(url)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            cleanUp(url, document)
        }
        document.versionWarning = ScriptedVersionWarning(true)
        switch failure {
        case .save:
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        case .cleanup:
            document.versionCleaner = { _, _ in throw CleanupRefused() }
        }
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        let model = try #require(document.model)
        try boxTheWord(in: model)
        let recorder = CloseRecorder()

        document.canClose(withDelegate: recorder, shouldClose: #selector(CloseRecorder.document(_:shouldClose:contextInfo:)),
                          contextInfo: nil)
        controller.state.answerLeave(.apply)
        await waitUntil { !recorder.answers.isEmpty }
        #expect(recorder.answers == [false], "the window stays open")
        let message = try #require(model.errorMessage, "the problem is shown")
        #expect(message.contains(failure == .save ? "couldn't be saved" : "couldn't be deleted"))
        #expect(model.pendingRedactionCount == 0, "the redaction is still in the window")
    }

    /// When the save after Apply Redaction or Password-protect fails, or the cleanup does, the change stays in the
    /// document; the older versions are deleted after its next successful save, and the user is told so.
    @Test(arguments: Failure.allCases)
    func versionsAreRemovedAfterTheNextSuccessfulSave(_ failure: Failure) async throws {
        let locked = folder.appending(path: "Later \(failure)")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["\(Self.word) report"]), named: "Report.pdf", in: locked)
        let document = try open(url)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            cleanUp(url, document)
        }
        try await makeVersions(of: document, at: url)
        document.versionWarning = ScriptedVersionWarning(true)
        switch failure {
        case .save:
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        case .cleanup:
            document.versionCleaner = { _, _ in throw CleanupRefused() }
        }
        let model = try #require(document.model)
        try boxTheWord(in: model)

        guard case .failed(let message) = await document.applyRedactionsRemovingVersions() else {
            Issue.record("Apply should not fully work")
            return
        }
        #expect(message.contains("after the next successful save"), "the user is told: \(message)")
        #expect(document.versionsNeedRemoving)
        #expect(!versions(of: url).isEmpty, "the older versions are still there for now")

        // The next save works: the older versions go, and the flag is cleared.
        switch failure {
        case .save:
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        case .cleanup:
            document.versionCleaner = { url, presenter in try VersionCleaner.removeOlderVersions(of: url, presenter: presenter) }
        }
        try await document.save(to: url, ofType: Self.pdfType, for: .saveOperation)
        await waitUntil { !document.versionsNeedRemoving }
        #expect(!document.versionsNeedRemoving)
        await expectNoVersionsLater(of: url)
        #expect(try !text(at: url).contains(Self.word), "the file holds the redaction")
    }

    /// A cleanup that fails again after the next save keeps the flag, and the one after that clears it.
    @Test func cleanupThatFailsAgainIsTriedOnTheSaveAfter() async throws {
        let url = try plainFile("Again.pdf")
        let document = try open(url)
        defer { cleanUp(url, document) }
        try await makeVersions(of: document, at: url)
        document.versionWarning = ScriptedVersionWarning(true)
        nonisolated(unsafe) var refusals = 2
        document.versionCleaner = { url, presenter in
            if refusals > 0 {
                refusals -= 1
                throw CleanupRefused()
            }
            try VersionCleaner.removeOlderVersions(of: url, presenter: presenter)
        }
        try boxTheWord(in: try #require(document.model))
        guard case .failed = await document.applyRedactionsRemovingVersions() else {
            Issue.record("the first cleanup is refused")
            return
        }
        #expect(document.versionsNeedRemoving)

        document.updateChangeCount(.changeDone)
        try await document.save(to: url, ofType: Self.pdfType, for: .saveOperation)
        await waitUntil { refusals == 0 }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(document.versionsNeedRemoving, "refused again: still to do")

        document.updateChangeCount(.changeDone)
        try await document.save(to: url, ofType: Self.pdfType, for: .saveOperation)
        await waitUntil { !document.versionsNeedRemoving }
        #expect(!document.versionsNeedRemoving)
        await expectNoVersionsLater(of: url)
    }

    @Test func revertStopsWhenApplyDoesNotFullyWork() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { cleanUp(url, document) }
        document.versionWarning = ScriptedVersionWarning(true)
        document.versionCleaner = { _, _ in throw CleanupRefused() }
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        var reverts = 0
        document.revertAfterQuestion = { _, _ in reverts += 1 }
        let model = try #require(document.model)
        try boxTheWord(in: model)

        document.revertToSaved(nil)
        controller.state.answerLeave(.apply)
        await waitUntil { model.errorMessage != nil }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(reverts == 0, "the redaction is not thrown away")
        #expect(model.errorMessage != nil)
    }

    /// The cleanup runs only once the version this save keeps is stored, so it is deleted too: the cleaner already
    /// sees one more version than there was before the save.
    @Test func cleanupComesAfterThePreSaveVersion() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { cleanUp(url, document) }
        try await makeVersions(of: document, at: url)
        // Every version of the earlier saves is stored by now.
        let before = await withCheckedContinuation { continuation in
            document.performAsynchronousFileAccess { done in
                done()
                continuation.resume(returning: versions(of: url).count)
            }
        }
        nonisolated(unsafe) var seen: Int?
        document.versionCleaner = { url, presenter in
            seen = NSFileVersion.otherVersionsOfItem(at: url)?.count ?? 0
            try VersionCleaner.removeOlderVersions(of: url, presenter: presenter)
        }
        document.versionWarning = ScriptedVersionWarning(true)
        try boxTheWord(in: try #require(document.model))

        #expect(await document.applyRedactionsRemovingVersions() == .done)
        #expect(seen == before + 1, "the version kept by this save is there when the cleanup runs")
        await expectNoVersionsLater(of: url)
    }

    // MARK: Where the warning is shown

    private func shownWindow() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        return window
    }

    private func sheetText(_ sheet: NSWindow) -> [String] {
        func texts(in view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + ((view as? NSButton).map { [$0.title] } ?? [])
                + view.subviews.flatMap(texts)
        }
        return sheet.contentView.map(texts) ?? []
    }

    /// The real alert: a sheet on the window it is given, with the exact text; Continue is true, Cancel false.
    @Test(arguments: [true, false])
    func realWarningIsASheetOnTheWindow(_ continues: Bool) async throws {
        let window = shownWindow()
        defer { window.close() }
        let task = Task { await VersionWarningAlert().confirmRemovingVersions(in: window) }
        await waitUntil { window.attachedSheet != nil }
        let sheet = try #require(window.attachedSheet)
        #expect(sheetText(sheet).contains(VersionWarningAlert.message))
        #expect(sheetText(sheet).contains("Continue"))
        #expect(sheetText(sheet).contains("Cancel"))
        window.endSheet(sheet, returnCode: continues ? .alertFirstButtonReturn : .alertSecondButtonReturn)
        let answer = await task.value
        #expect(answer == continues)
    }

    /// A question just answered on the window may still be closing when the warning starts: the warning waits on
    /// the window for it and then shows, instead of being hung on the closing sheet.
    @Test func realWarningWaitsForASheetStillClosing() async throws {
        let window = shownWindow()
        defer { window.close() }
        let closing = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                               backing: .buffered, defer: false)
        closing.isReleasedWhenClosed = false
        window.beginSheet(closing, completionHandler: nil)
        await waitUntil { window.attachedSheet === closing }

        let task = Task { await VersionWarningAlert().confirmRemovingVersions(in: window) }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(window.attachedSheet === closing, "the warning waits its turn")
        window.endSheet(closing)
        await waitUntil { window.attachedSheet != nil && window.attachedSheet !== closing }
        let sheet = try #require(window.attachedSheet)
        #expect(sheetText(sheet).contains(VersionWarningAlert.message))
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        let answer = await task.value
        #expect(answer)
    }

    /// Redact: the warning goes on the document window itself, never on a sheet attached to it (an alert closing
    /// there would take the warning with it). Protect: on the window the Protect sheet hands over.
    @Test func warningGoesOnTheDocumentWindowOrTheGivenOne() async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { cleanUp(url, document) }
        let warning = ScriptedVersionWarning(false)
        document.versionWarning = warning
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        let window = try #require(controller.window)
        let closing = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                               backing: .buffered, defer: false)
        closing.isReleasedWhenClosed = false
        window.beginSheet(closing, completionHandler: nil)
        defer { window.endSheet(closing) }
        try boxTheWord(in: try #require(document.model))

        #expect(await document.applyRedactionsRemovingVersions() == .cancelled)
        let protectSheet = NSWindow()
        #expect(await controller.state.protect(password: "secret", warningOn: protectSheet) == nil)
        #expect(warning.windows.count == 2)
        #expect(warning.windows.first! === window)
        #expect(warning.windows.last! === protectSheet)
    }

    /// Controller ruling: Protect asks about waiting redaction boxes first, as Remove Password does.
    @Test(arguments: [ReaderWindowState.LeaveAnswer.apply, .discard, .cancel])
    func protectAsksAboutRedactionBoxesFirst(_ answer: ReaderWindowState.LeaveAnswer) async throws {
        let url = try plainFile()
        let document = try open(url)
        defer { cleanUp(url, document) }
        document.versionWarning = ScriptedVersionWarning(true)
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        let model = try #require(document.model)
        try boxTheWord(in: model)

        controller.protectDocument(nil)
        #expect(model.leaveRequest == .protect)
        #expect(!controller.state.showProtect, "not before the answer")
        controller.state.answerLeave(answer)
        await waitUntil { answer == .cancel || controller.state.showProtect }
        #expect(controller.state.showProtect == (answer != .cancel))
        #expect(model.pendingRedactionCount == (answer == .cancel ? 1 : 0))
    }
}
