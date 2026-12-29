import Foundation
import PDFKit
import Testing
import UIKit
@testable import PDFoundry

/// An autosave that began before Revert, Protect or Reload is older than what they wrote: it neither lands after it nor
/// says how things stand. And Protect of a closed file never overwrites a version it hasn't read.
@MainActor
struct OldSaveTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("OldSaveTests")
    }

    /// The reader with an edit whose write was handed to the background, its result not yet heard.
    private func writing() async throws -> (ReaderModel, URL, Data) {
        let original = MarkupFixture.textPDF(["First page"])
        let url = try MarkupFixture.write(original, named: "Doc.pdf", in: folder)
        let (model, _) = await MarkupFixture.open(url, savesInBackground: true)
        model.recovery = Recovery(folder: folder.appending(path: "Recovery"))
        let fake = BackgroundSaveTests.FakeGuard()
        model.backgroundGuard = fake
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: 80, y: 300, width: 150, height: 60))
        while fake.begun == 0 { await Task.yield() }
        return (model, url, original)
    }

    @Test func revertStaysRevertedWhileAnAutosaveIsUnderWay() async throws {
        for _ in 0..<5 {
            let (model, url, original) = try await writing()
            #expect(!model.canRevert)
            // Revert is offered once an edit was saved: a second one gives it, and a third is under way.
            await model.saved()
            #expect(model.canRevert)
            let fake = BackgroundSaveTests.FakeGuard()
            model.backgroundGuard = fake
            MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: 80, y: 420, width: 150, height: 60))
            while fake.begun == 0 { await Task.yield() }

            #expect(model.revertToOriginal())
            await model.saved()
            #expect(!model.canRevert, "there is nothing left to revert")
            #expect(try Data(contentsOf: url) == original, "the older edit did not land after it")
            #expect(model.saveProblem == nil)
        }
    }

    @Test func anOldFailureIsNotReportedAfterReload() async throws {
        let (model, url, _) = try await writing()
        // Whatever the autosave met, the reader now shows the file as it is.
        await model.reloadFromSource()
        await model.saved()
        #expect(model.saveProblem == nil && !model.canRevert)
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == model.document?.page(at: 0)?.annotations.count,
                "the file and the reader show the same")
    }

    @Test func protectIsNotUndoneByAnOldAutosave() async throws {
        let (model, url, _) = try await writing()
        #expect(model.protect(with: "pw"))
        await model.saved()
        let saved = try #require(PDFDocument(url: url))
        #expect(saved.isLocked && saved.unlock(withPassword: "pw"))
        #expect(saved.page(at: 0)?.annotations.count == 1 && model.saveProblem == nil && model.canRevert)
    }

    // MARK: The channel

    private func job(_ text: String, _ url: URL, generation: Int? = nil) -> SaveChannel.Job {
        .init(data: Data(text.utf8), url: url, atomic: false, recovery: nil, force: false, generation: generation)
    }

    @Test func anOldWriteDoesNotLandLate() throws {
        let url = try MarkupFixture.write(Data("one".utf8), named: "A.pdf", in: folder)
        let channel = SaveChannel()
        channel.setBaseline(FileBaseline(data: Data("one".utf8), stamp: FileStamp.read(url)))
        let old = job("old", url, generation: channel.generation)
        #expect(channel.write(job("new", url)) == .written)
        #expect(channel.write(old) == .superseded)
        #expect(try Data(contentsOf: url) == Data("new".utf8))
        // Autosaves do not outdate each other.
        #expect(channel.write(job("next", url, generation: channel.generation)) == .written)
        #expect(channel.write(job("last", url, generation: channel.generation)) == .written)
        #expect(try Data(contentsOf: url) == Data("last".utf8))
    }

    /// Protect that couldn't write leaves the edit that was on its way alone: it is still the newest.
    @Test func aWriteThatFailedOutdatesNothing() throws {
        let url = try MarkupFixture.write(Data("one".utf8), named: "A.pdf", in: folder)
        let channel = SaveChannel()
        channel.setBaseline(FileBaseline(data: Data("one".utf8), stamp: FileStamp.read(url)))
        let old = job("edit", url, generation: channel.generation)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        #expect(channel.write(job("direct", url)) == .failed(.refused))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(channel.write(old) == .written)
        #expect(try Data(contentsOf: url) == Data("edit".utf8))
    }

    @Test func aNewBaselineOutdatesOldWrites() throws {
        let url = try MarkupFixture.write(Data("one".utf8), named: "A.pdf", in: folder)
        let channel = SaveChannel()
        channel.setBaseline(FileBaseline(data: Data("one".utf8), stamp: FileStamp.read(url)))
        let old = job("old", url, generation: channel.generation)
        channel.setBaseline(FileBaseline(data: Data("one".utf8), stamp: FileStamp.read(url)))
        #expect(channel.write(old) == .superseded)
        #expect(try Data(contentsOf: url) == Data("one".utf8))
    }

    // MARK: Protect from the Tools tab

    @Test(arguments: [true, false])
    func protectNeverOverwritesAVersionItHasNotRead(atomic: Bool) async throws {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["Read"]), named: "Lease.pdf", in: folder)
        let other = MarkupFixture.textPDF(["Changed elsewhere"])
        await #expect(throws: PDFoundryError.changedElsewhere("Lease")) {
            try await DocumentStore.protectFile(at: url, named: "Lease", password: "pw", atomic: atomic, recovery: nil) { url in
                let data = try? Data(contentsOf: url)
                try? other.write(to: url)
                return data
            }
        }
        #expect(try Data(contentsOf: url) == other)

        try await DocumentStore.protectFile(at: url, named: "Lease", password: "pw", atomic: atomic, recovery: nil)
        #expect(PDFDocument(url: url)?.isLocked == true, "unchanged, it is protected")
    }

    @Test func protectDoesNotBringBackAFileThatIsGone() async throws {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["Read"]), named: "Gone.pdf", in: folder)
        await #expect(throws: PDFoundryError.unreadable("Gone")) {
            try await DocumentStore.protectFile(at: url, named: "Gone", password: "pw", atomic: true, recovery: nil) { url in
                defer { try? FileManager.default.removeItem(at: url) }
                return try? Data(contentsOf: url)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
