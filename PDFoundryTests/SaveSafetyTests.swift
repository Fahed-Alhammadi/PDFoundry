import PDFKit
import Testing
import UIKit
@testable import PDFoundry

/// A save never silently overwrites a file another app or device changed after it was read, and an in-place write
/// that is cut short can be put back after a restart.
@MainActor
struct SaveSafetyTests {
    private let folder: URL
    private let recovery: Recovery

    init() throws {
        folder = try MarkupFixture.folder("SaveSafetyTests")
        recovery = Recovery(folder: folder.appending(path: "Recovery"))
    }

    private func open(_ name: String = "Doc.pdf") async throws -> (ReaderModel, URL) {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["First page", "Second page"]), named: name, in: folder)
        let (model, _) = await MarkupFixture.open(url)
        model.recovery = recovery
        return (model, url)
    }

    private func sign(_ model: ReaderModel, y: CGFloat = 300) {
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: 80, y: y, width: 150, height: 60))
    }

    /// Another app writes a different PDF over the file.
    private func changeOutside(_ url: URL, pages: [String] = ["Changed elsewhere"]) throws -> Data {
        let data = MarkupFixture.textPDF(pages)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: url.path)
        return data
    }

    /// The file as it is now.
    private func baseline(of url: URL, stamp: (URL) -> FileStamp? = FileStamp.read) -> FileBaseline? {
        (try? Data(contentsOf: url)).map { FileBaseline(data: $0, stamp: stamp(url)) }
    }

    // MARK: The check itself

    @Test func anUnchangedFileIsUnchanged() throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 one".utf8), named: "A.pdf", in: folder)
        let baseline = try #require(self.baseline(of: url))
        #expect(FileCheck.check(url, against: baseline) == .unchanged(baseline))
    }

    @Test func aNewStampWithChangedContentsIsAConflict() throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 one".utf8), named: "A.pdf", in: folder)
        let baseline = try #require(self.baseline(of: url))
        _ = try changeOutside(url)
        #expect(FileCheck.check(url, against: baseline) == .changed)
    }

    @Test func unchangedContentsWithANewDateAreNoConflict() throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 one".utf8), named: "A.pdf", in: folder)
        let baseline = try #require(self.baseline(of: url))
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(120)], ofItemAtPath: url.path)
        guard case .unchanged(let updated) = FileCheck.check(url, against: baseline) else {
            Issue.record("touched but not changed must not be a conflict")
            return
        }
        #expect(updated.hash == baseline.hash)
        #expect(updated.stamp != baseline.stamp, "the stamp is brought up to date")
        #expect(FileCheck.check(url, against: updated) == .unchanged(updated))
    }

    @Test func aProviderWithoutDatesIsCheckedByContents() throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 one".utf8), named: "A.pdf", in: folder)
        let noDate: (URL) -> FileStamp? = { _ in FileStamp(date: nil, size: 12) }
        let baseline = try #require(self.baseline(of: url, stamp: noDate))
        #expect(FileCheck.check(url, against: baseline, stamp: noDate) == .unchanged(baseline))
        // Same size, same (missing) date, other bytes: only the contents tell.
        try Data("%PDF-1.4 two".utf8).write(to: url)
        #expect(FileCheck.check(url, against: baseline, stamp: noDate) == .changed)
    }

    @Test func aMissingFileIsMissing() throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 one".utf8), named: "A.pdf", in: folder)
        let baseline = try #require(self.baseline(of: url))
        try FileManager.default.removeItem(at: url)
        #expect(FileCheck.check(url, against: baseline) == .missing)
    }

    // MARK: The reader

    @Test func editsSaveNormallyAndKeepTheBaselineCurrent() async throws {
        let (model, url) = try await open()
        sign(model)
        sign(model, y: 450)
        #expect(model.saveProblem == nil)
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == 2)
    }

    @Test func aFileChangedElsewhereIsNeverOverwritten() async throws {
        let (model, url) = try await open()
        let outside = try changeOutside(url)

        sign(model)

        #expect(try Data(contentsOf: url) == outside, "the other version is untouched")
        #expect(model.saveProblem == .changedElsewhere)
        #expect(model.showSaveProblem)
        #expect(model.document?.page(at: 0)?.annotations.count == 1, "the edit is kept in memory")

        // Autosave stays paused: later edits don't write either, and don't ask again.
        model.showSaveProblem = false
        sign(model, y: 450)
        #expect(try Data(contentsOf: url) == outside)
        #expect(!model.showSaveProblem)
        #expect(model.saveProblem == .changedElsewhere)
    }

    @Test func touchingTheFileWithoutChangingItIsNoConflict() async throws {
        let (model, url) = try await open()
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(90)], ofItemAtPath: url.path)
        sign(model)
        #expect(model.saveProblem == nil)
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == 1)
    }

    @Test func replaceWritesTheEditsAndSavingCarriesOn() async throws {
        let (model, url) = try await open()
        _ = try changeOutside(url)
        sign(model)
        #expect(model.saveProblem == .changedElsewhere)

        #expect(model.replaceSource())
        #expect(model.saveProblem == nil)
        let written = try #require(PDFDocument(url: url))
        #expect(written.pageCount == 2)
        #expect(written.page(at: 0)?.annotations.count == 1)

        sign(model, y: 450)
        #expect(model.saveProblem == nil, "the new baseline is the file just written")
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == 2)
    }

    @Test func reloadOpensTheChangedFileAndClearsHistory() async throws {
        let (model, url) = try await open()
        let outside = try changeOutside(url, pages: ["Changed elsewhere", "Two", "Three"])
        sign(model)
        model.undo() // the step goes to Redo
        sign(model)
        #expect(model.canUndo)

        await model.reloadFromSource()

        #expect(model.saveProblem == nil)
        #expect(model.document?.pageCount == 3)
        #expect(!model.canUndo)
        #expect(!model.canRedo)
        #expect(try Data(contentsOf: url) == outside, "reloading writes nothing")

        sign(model)
        #expect(model.saveProblem == nil)
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == 1)
    }

    @Test func aMissingFileIsNotWrittenAndOffersACopy() async throws {
        let (model, url) = try await open()
        try FileManager.default.removeItem(at: url)
        sign(model)
        #expect(model.saveProblem == .unreachable)
        #expect(model.showSaveProblem)
        #expect(!FileManager.default.fileExists(atPath: url.path), "nothing is written in its place")
    }

    @Test func savingACopyContinuesOnTheCopy() async throws {
        let (model, url) = try await open()
        let outside = try changeOutside(url)
        sign(model)
        let copy = folder.appending(path: "Doc 2.pdf")
        let document = try #require(model.document)
        #expect(document.write(to: copy))

        model.continueOn(copy)

        #expect(model.url == copy)
        #expect(model.saveProblem == nil)
        sign(model, y: 450)
        #expect(PDFDocument(url: copy)?.page(at: 0)?.annotations.count == 2)
        #expect(try Data(contentsOf: url) == outside, "the original is not touched")
    }

    @Test func revertChecksToo() async throws {
        let (model, url) = try await open()
        sign(model)
        let outside = try changeOutside(url)
        #expect(model.revertToOriginal() == false)
        #expect(try Data(contentsOf: url) == outside)
        #expect(model.saveProblem == .changedElsewhere)
    }

    // MARK: Recovery copies

    @Test func aGoodWriteLeavesNoRecoveryRecord() throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 old".utf8), named: "A.pdf", in: folder)
        #expect(PDFOperations.writeInPlace(Data("%PDF-1.4 new".utf8), to: url, recovery: recovery))
        #expect(try Data(contentsOf: url) == Data("%PDF-1.4 new".utf8))
        #expect(recovery.records().isEmpty)
    }

    @Test func aCopyIsKeptWhileTheWriteRuns() throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 old".utf8), named: "A.pdf", in: folder)
        var seen: [Recovery.Record] = []
        var copy: Data?
        #expect(PDFOperations.writeInPlace(Data("%PDF-1.4 new".utf8), to: url, recovery: recovery) { data, target in
            seen = recovery.records()
            copy = seen.first.flatMap { try? Data(contentsOf: recovery.copyURL(for: $0)) }
            try data.write(to: target)
        })
        #expect(seen.count == 1)
        #expect(copy == Data("%PDF-1.4 old".utf8))
        #expect(recovery.records().isEmpty)
    }

    @Test func libraryWritesNeedNoRecoveryCopy() throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 old".utf8), named: "A.pdf", in: folder)
        var seen: [Recovery.Record] = [Recovery.Record(id: "x", bookmark: Data(), expected: Data(), name: "x", created: .now)]
        #expect(PDFOperations.writeInPlace(Data("%PDF-1.4 new".utf8), to: url, atomic: true, recovery: recovery) { data, target in
            seen = recovery.records()
            try data.write(to: target, options: .atomic)
        })
        #expect(seen.isEmpty)
    }

    @Test func anInterruptedWriteIsOfferedAndCanBeRestored() async throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 old".utf8), named: "Lease.pdf", in: folder)
        // The app is killed half way: the file is cut short and the record stays behind.
        let record = try recovery.begin(target: url, previous: Data("%PDF-1.4 old".utf8), writing: Data("%PDF-1.4 new!".utf8))
        try Data("%PDF".utf8).write(to: url)

        let pending = await recovery.pending()
        #expect(pending.count == 1)
        #expect(pending.first?.record.name == "Lease")
        #expect(pending.first?.record.id == record.id)

        #expect(recovery.restore(try #require(pending.first)))
        #expect(try Data(contentsOf: url) == Data("%PDF-1.4 old".utf8))
        #expect(recovery.records().isEmpty)
    }

    @Test func keepingTheCurrentFileDeletesTheRecord() async throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 old".utf8), named: "Lease.pdf", in: folder)
        _ = try recovery.begin(target: url, previous: Data("%PDF-1.4 old".utf8), writing: Data("%PDF-1.4 new!".utf8))
        try Data("%PDF".utf8).write(to: url)
        let pending = try #require(await recovery.pending().first)
        recovery.discard(pending)
        #expect(recovery.records().isEmpty)
        #expect(try Data(contentsOf: url) == Data("%PDF".utf8))
    }

    @Test func aWriteThatFinishedBeforeTheCrashIsNotOffered() async throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 old".utf8), named: "Lease.pdf", in: folder)
        _ = try recovery.begin(target: url, previous: Data("%PDF-1.4 old".utf8), writing: Data("%PDF-1.4 new!".utf8))
        try Data("%PDF-1.4 new!".utf8).write(to: url)
        #expect(await recovery.pending().isEmpty)
        #expect(recovery.records().isEmpty, "the finished record is cleaned up")
    }

    @Test func aWriteThatFailsIsRolledBackAndLeavesNoRecord() throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 old".utf8), named: "A.pdf", in: folder)
        struct DiskFull: Error {}
        #expect(!PDFOperations.writeInPlace(Data("%PDF-1.4 new".utf8), to: url, recovery: recovery) { data, target in
            try data.prefix(4).write(to: target)
            throw DiskFull()
        })
        #expect(try Data(contentsOf: url) == Data("%PDF-1.4 old".utf8))
        #expect(recovery.records().isEmpty)
    }

    @Test func aWriteThatReadsBackWrongIsRefused() throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 old".utf8), named: "A.pdf", in: folder)
        #expect(!PDFOperations.writeInPlace(Data("%PDF-1.4 new".utf8), to: url, recovery: recovery) { data, target in
            try data.prefix(5).write(to: target) // "succeeds" but the file isn't what was written
        })
        #expect(try Data(contentsOf: url) == Data("%PDF-1.4 old".utf8), "the previous bytes are put back")
        #expect(recovery.records().isEmpty)
    }

    @Test func readerSavesUseTheRecoveryCopy() async throws {
        let (model, url) = try await open()
        sign(model)
        #expect(recovery.records().isEmpty, "a finished save cleans up after itself")
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == 1)
    }
}
