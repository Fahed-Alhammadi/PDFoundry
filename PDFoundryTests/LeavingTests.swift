import PDFKit
import Testing
import UIKit
@testable import PDFoundry

/// Leaving a document, sharing and printing it: edits that aren't saved are never lost without a word, and nothing
/// goes out with redaction boxes still waiting.
@MainActor
struct LeavingTests {
    private let folder: URL
    private let library: URL
    private let elsewhere: URL

    init() throws {
        folder = try MarkupFixture.folder("LeavingTests")
        library = folder.appending(path: "Library")
        elsewhere = folder.appending(path: "Elsewhere")
        for place in [library, elsewhere] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
    }

    private func makeStore() -> DocumentStore {
        DocumentStore(directory: library, linksFile: folder.appending(path: "opened.json"), copyRoots: [], pinsFile: folder.appending(path: "pins.json"))
    }

    /// A document open in the reader, as the Documents tab shows it.
    private func open(_ name: String, in store: DocumentStore, data: Data = MarkupFixture.textPDF(["First", "Second"])) async throws -> (ReaderModel, URL) {
        let url = try MarkupFixture.write(data, named: name + ".pdf", in: elsewhere)
        let (model, _) = await MarkupFixture.open(url, savesInBackground: true)
        model.recovery = nil
        store.path = [url]
        store.attach(model)
        return (model, url)
    }

    private func sign(_ model: ReaderModel, y: CGFloat = 200) {
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: 80, y: y, width: 150, height: 60))
    }

    private func marks(_ url: URL) -> Int { PDFDocument(url: url)?.page(at: 0)?.annotations.count ?? -1 }

    private func lock(_ url: URL, _ on: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: on ? 0o444 : 0o644], ofItemAtPath: url.path)
    }

    // MARK: Try Again

    @Test func tryAgainSaysWhetherItWorked() async throws {
        let (model, url) = try await open("Lease", in: makeStore())
        let away = elsewhere.appending(path: "Away.pdf")
        try FileManager.default.moveItem(at: url, to: away)
        sign(model)
        await model.saved()
        #expect(model.saveProblem == .unreachable && model.askBeforeLeaving() && model.isLeaving)

        #expect(await model.retrySave() == false, "still away: the reader must not close")
        #expect(model.saveProblem == .unreachable && model.hasUnsavedEdits && model.isLeaving)

        try FileManager.default.moveItem(at: away, to: url)
        #expect(await model.retrySave())
        #expect(model.saveProblem == nil && marks(url) == 1)
    }

    // MARK: After the reader has closed

    @Test func aSaveThatFailsAfterClosingIsSaidAndTheEditsAreKept() async throws {
        let store = makeStore()
        let (model, url) = try await open("Lease", in: store)
        try MarkupFixture.textPDF(["Changed elsewhere"]).write(to: url)
        sign(model)
        store.path = []
        await store.settleReaders()

        #expect(store.unsavedReader === model && store.showUnsaved && !model.showSaveProblem)
        #expect(store.keptReader(for: url) === model, "opened again, it is the same reader with its edits")
        store.show(url)
        store.attach(model)
        #expect(store.unsavedReader == nil && !store.showUnsaved && store.path == [url])
        #expect(model.replaceSource())
        store.path = []
        await store.settleReaders()
        #expect(store.unsavedReader == nil && store.keptReader(for: url) == nil && marks(url) == 1)
    }

    @Test func aReaderClosedNormallyIsLetGo() async throws {
        let store = makeStore()
        let (model, url) = try await open("Lease", in: store)
        sign(model)
        store.path = []
        await store.settleReaders()
        #expect(store.unsavedReader == nil && store.keptReader(for: url) == nil && marks(url) == 1)
    }

    @Test func closingWithoutSavingIsAskedForAndThenFinal() async throws {
        let store = makeStore()
        let (model, url) = try await open("Lease", in: store)
        try lock(url, true)
        sign(model)
        await model.saved()
        #expect(model.saveProblem == .refused)
        #expect(model.askBeforeLeaving(), "Back asks, also after the first alert was closed")
        model.closeWithoutSaving()
        try lock(url, false)
        store.path = []
        await store.settleReaders()
        #expect(store.unsavedReader == nil && marks(url) == 0)
    }

    // MARK: Another document arrives

    @Test func anotherDocumentWaitsForTheAnswer() async throws {
        let store = makeStore()
        let (model, first) = try await open("Lease", in: store)
        let second = elsewhere.appending(path: "Mail.pdf")
        model.addRedaction(CGRect(x: 10, y: 10, width: 100, height: 40), page: 0)

        store.show(second)
        #expect(store.path == [first] && store.waitingOpen == second && model.wantsToLeave)
        store.stay()
        #expect(!store.openWaiting() && store.path == [first], "Cancel: the open document stays")

        model.discardRedactions()
        try MarkupFixture.textPDF(["Changed elsewhere"]).write(to: first)
        sign(model)
        await model.saved()
        store.show(second)
        #expect(store.path == [first] && store.waitingOpen == second)
        #expect(store.openWaiting() && store.path == [second])
    }

    @Test func anotherDocumentOpensAtOnceWhenNothingWaits() async throws {
        let store = makeStore()
        let (model, first) = try await open("Lease", in: store)
        model.beginDrawing()
        model.drawing.strokes = [MarkupFixture.stroke(from: CGPoint(x: 100, y: 200), to: CGPoint(x: 200, y: 260))]
        let second = elsewhere.appending(path: "Mail.pdf")
        store.show(second)
        #expect(store.path == [second])
        await store.settleReaders()
        #expect(marks(first) == 1, "a drawing not finished with Done is kept")
    }

    // MARK: Share and print

    @Test func shareAndPrintAskWhileBoxesWait() async throws {
        let (model, _) = try await open("Lease", in: makeStore(), data: MarkupFixture.textPDF(["ZEPHYRQUOTA"]))
        for request in [ReaderModel.LeaveRequest.share, .print] {
            #expect(!model.askAboutRedactions(before: request))
        }
        model.addRedaction(CGRect(x: 80, y: 660, width: 200, height: 40), page: 0)
        for request in [ReaderModel.LeaveRequest.share, .print] {
            #expect(model.askAboutRedactions(before: request) && model.leaveRequest == request)
            let question = ReaderModel.redactionQuestion(before: request)
            #expect(question.contains("not applied yet") && question.contains("can still be read"))
            model.leaveRequest = nil
        }
        #expect(await model.applyRedactions())
        let shared = try #require(model.temporaryCopy())
        defer { TemporaryFiles.remove(shared) }
        #expect(!RedactionTests.contains("ZEPHYRQUOTA", inFile: try Data(contentsOf: shared)))
        #expect(!RedactionTests.contains("ZEPHYRQUOTA", inFile: try model.printData()))
    }

    @Test func aProtectedDocumentPrintsWithoutAskingForItsPassword() async throws {
        let url = elsewhere.appending(path: "Secret.pdf")
        let plain = try #require(PDFDocument(data: MarkupFixture.textPDF(["Printed words"])))
        #expect(plain.write(to: url, withOptions: PDFOperations.writeOptions(password: "pw")))
        let (model, _) = await MarkupFixture.open(url, password: "pw")
        let data = try model.printData()
        let printed = try #require(PDFDocument(data: data))
        #expect(!printed.isEncrypted && printed.string?.contains("Printed words") == true)
        #expect(UIPrintInteractionController.canPrint(data))
        #expect(PDFDocument(url: url)?.isLocked == true, "the file keeps its password")
    }

    @Test func aDocumentThatMayNotBePrintedSaysSo() async throws {
        let url = elsewhere.appending(path: "Restricted.pdf")
        let plain = try #require(PDFDocument(data: MarkupFixture.textPDF(["Words"])))
        #expect(plain.write(to: url, withOptions: [.ownerPasswordOption: "owner", .userPasswordOption: "",
                                                   .accessPermissionsOption: NSNumber(value: PDFAccessPermissions.allowsContentCopying.rawValue)]))
        let (model, _) = await MarkupFixture.open(url)
        #expect(throws: PDFoundryError.printingNotAllowed("Restricted")) { try model.printData() }
    }

    @Test func aTitleSetHereIsInTheSharedCopyAndInSaveACopy() async throws {
        let store = makeStore()
        let (model, _) = try await open("Plain", in: store)
        #expect(model.info.title.isEmpty)
        model.setInfo(.init(title: "Lease 2027", author: "Ada"))
        let shared = try #require(model.temporaryCopy())
        defer { TemporaryFiles.remove(shared) }
        let copy = try await store.save(try #require(model.document), named: "Copy")
        for url in [shared, copy] {
            let attributes = try #require(PDFDocument(url: url)?.documentAttributes)
            #expect(DocumentInfo.Editable(attributes) == .init(title: "Lease 2027", author: "Ada"))
        }
    }

    // MARK: Why a file wasn't written

    @Test func theReasonIsTheRealOne() throws {
        #expect(WriteFailure(CocoaError(.fileWriteOutOfSpace)) == .noSpace)
        #expect(WriteFailure(CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])) == .noSpace)
        #expect(WriteFailure(CocoaError(.fileWriteNoPermission)) == .refused)
        #expect(WriteFailure(CocoaError(.fileWriteUnknown)) == .other && WriteFailure(nil) == .other)
        let url = try MarkupFixture.write(Data("old".utf8), named: "A.pdf", in: elsewhere)
        let failure = PDFOperations.overwrite(url, with: Data("new".utf8), atomic: false, recovery: nil) { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        #expect(failure == .noSpace)
        #expect(ReaderModel.SaveProblem.noSpace.message("A").contains("storage") && !ReaderModel.SaveProblem.refused.message("A").contains("storage"))
    }

    @Test func aPasswordThatCannotBeSetKeepsWaitingEdits() async throws {
        let (model, url) = try await open("Lease", in: makeStore())
        try lock(url, true)
        sign(model)
        #expect(!model.protect(with: "pw"))
        #expect(model.errorMessage?.isEmpty == false && !model.isProtected)
        await model.saved()
        #expect(model.saveProblem == .refused, "the edit that was waiting is still known not to be saved")
        try lock(url, false)
        #expect(await model.retrySave() && marks(url) == 1)
    }
}
