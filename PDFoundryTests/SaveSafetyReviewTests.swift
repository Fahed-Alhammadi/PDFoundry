import PDFKit
import Testing
#if os(iOS)
import UIKit
#else
import AppKit
#endif
@testable import PDFoundry

/// Fixes from the review of the save-safety work: Protect from Tools, the launch question, saves off the main
/// thread, recovery-copy fallbacks and pins of files opened in place.
@MainActor
struct SaveSafetyReviewTests {
    private let folder: URL
    private let recovery: Recovery

    init() throws {
        folder = try MarkupFixture.folder("SaveSafetyReviewTests")
        recovery = Recovery(folder: folder.appending(path: "Recovery"))
    }

    private func sign(_ model: ReaderModel, y: CGFloat = 300) {
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: 80, y: y, width: 150, height: 60))
    }

    private func changeOutside(_ url: URL) throws -> Data {
        let data = MarkupFixture.textPDF(["Changed elsewhere"])
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: url.path)
        return data
    }

    #if os(iOS)
    private func makeStore() throws -> (DocumentStore, URL, URL) {
        let library = folder.appending(path: "Library")
        let elsewhere = folder.appending(path: "Elsewhere")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let store = DocumentStore(directory: library, linksFile: folder.appending(path: "opened.json"), copyRoots: [],
                                  pinsFile: folder.appending(path: "pins.json"))
        return (store, library, elsewhere)
    }
    #endif

    // MARK: 1. Protect from Tools goes through the open reader

    #if os(iOS)
    @Test func protectWithAnOpenReaderNeverOverwritesAnOutsideChange() async throws {
        let (store, _, elsewhere) = try makeStore()
        let lease = try MarkupFixture.write(MarkupFixture.textPDF(["Lease"]), named: "Lease.pdf", in: elsewhere)
        try await store.open([lease])
        let (model, _) = await MarkupFixture.open(lease)
        model.recovery = recovery
        store.attach(model)
        let outside = try changeOutside(lease)

        await #expect(throws: PDFoundryError.self) { try await store.protect(lease, password: "pw") }

        #expect(try Data(contentsOf: lease) == outside, "the other device's version is untouched")
        #expect(PDFDocument(url: lease)?.isEncrypted == false)
        #expect(model.saveProblem == .changedElsewhere)
        #expect(!model.isProtected)
        sign(model)
        #expect(try Data(contentsOf: lease) == outside, "and the next autosave doesn't overwrite it either")
    }

    @Test func protectWithAnOpenReaderEncryptsTheReadersDocument() async throws {
        let (store, _, elsewhere) = try makeStore()
        let lease = try MarkupFixture.write(MarkupFixture.textPDF(["Lease"]), named: "Lease.pdf", in: elsewhere)
        try await store.open([lease])
        let (model, _) = await MarkupFixture.open(lease)
        model.recovery = recovery
        store.attach(model)
        sign(model)

        try await store.protect(lease, password: "pw")

        #expect(model.isProtected)
        let saved = try #require(PDFDocument(url: lease))
        #expect(saved.isLocked)
        #expect(saved.unlock(withPassword: "pw"))
        #expect(saved.page(at: 0)?.annotations.count == 1, "the reader's edits are in the protected file")
        sign(model, y: 450)
        #expect(model.saveProblem == nil)
    }
    #endif

    // MARK: 2. The question at launch

    @Test func aWriteThatNeverStartedIsNotOffered() async throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 old".utf8), named: "Lease.pdf", in: folder)
        _ = try recovery.begin(target: url, previous: Data("%PDF-1.4 old".utf8), writing: Data("%PDF-1.4 new!".utf8))
        // Killed after the copy was made, before the file was touched.
        #expect(await recovery.pending().isEmpty)
        #expect(recovery.records().isEmpty)
    }

    @Test func aFileChangedSinceIsFlagged() async throws {
        let url = try MarkupFixture.write(Data("%PDF-1.4 old".utf8), named: "Lease.pdf", in: folder)
        _ = try recovery.begin(target: url, previous: Data("%PDF-1.4 old".utf8), writing: Data("%PDF-1.4 new!".utf8))
        try Data("%PDF".utf8).write(to: url)
        #expect(await recovery.pending().first?.changedSince == false, "cut short just now")

        try Data("%PDF-1.4 someone else".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(3600)], ofItemAtPath: url.path)
        let pending = try #require(await recovery.pending().first)
        #expect(pending.changedSince, "the file was written well after the save began")
    }

    // MARK: 3. Saves off the main thread, in order

    private func openInBackground() async throws -> (ReaderModel, URL) {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["First page", "Second page"]), named: "Doc.pdf", in: folder)
        let (model, _) = await MarkupFixture.open(url, savesInBackground: true)
        model.recovery = recovery
        return (model, url)
    }

    #if os(iOS) // view positions: on the Mac the PDFView's y axis points up, so these land elsewhere
    @Test func backgroundSavesLandInOrder() async throws {
        let (model, url) = try await openInBackground()
        sign(model, y: 120)
        sign(model, y: 200)
        sign(model, y: 280)
        model.undo()
        await model.saved()
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == 2, "the last state wins")
        #expect(model.saveProblem == nil)
        #expect(recovery.records().isEmpty)
        sign(model, y: 420)
        await model.saved()
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == 3)
    }
    #endif

    /// Signs inside the first page wherever the view shows it, `at` of the way down it. Fixed view positions land
    /// beside the page on the Mac now and then (its y axis points up and the page is not always laid out the same).
    private func signOnFirstPage(_ model: ReaderModel, at fraction: CGFloat) throws {
        let view = try #require(model.pdfView)
        let page = try #require(model.document?.page(at: 0))
        let shown = view.convert(page.bounds(for: view.displayBox), from: page)
        let rect = CGRect(x: shown.minX + shown.width * 0.15, y: shown.minY + (shown.height - 40) * fraction, width: 90, height: 36)
        MarkupFixture.place(MarkupFixture.signature, in: model, at: rect)
    }

    @Test func backgroundSavesStillCheckForOutsideChanges() async throws {
        let (model, url) = try await openInBackground()
        try signOnFirstPage(model, at: 0.2)
        await model.saved()
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == 1)
        let outside = try changeOutside(url)
        try signOnFirstPage(model, at: 0.5)
        try signOnFirstPage(model, at: 0.8)
        await model.saved()
        #expect(try Data(contentsOf: url) == outside)
        #expect(model.saveProblem == .changedElsewhere)
        #expect(model.replaceSource())
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == 3)
    }

    // MARK: 4–5. Recovery copy fallbacks

    @Test func aRecoveryCopyThatCantBeMadeFallsBackToTheInMemoryCopy() throws {
        // The recovery folder's place is taken by a file, so no copy can be written there.
        let blocked = Recovery(folder: try MarkupFixture.write(Data("x".utf8), named: "NotAFolder", in: folder))
        let url = try MarkupFixture.write(Data("%PDF-1.4 old".utf8), named: "A.pdf", in: folder)
        #expect(PDFOperations.writeInPlace(Data("%PDF-1.4 new".utf8), to: url, recovery: blocked))
        #expect(try Data(contentsOf: url) == Data("%PDF-1.4 new".utf8))

        struct DiskFull: Error {}
        #expect(!PDFOperations.writeInPlace(Data("%PDF-1.4 newer".utf8), to: url, recovery: blocked) { data, target in
            try data.prefix(3).write(to: target)
            throw DiskFull()
        })
        #expect(try Data(contentsOf: url) == Data("%PDF-1.4 new".utf8), "still rolled back from memory")
    }

    // MARK: 6. Pins of files opened in place follow the file

    #if os(iOS)
    @Test func aPinnedFileOpenedInPlaceStaysPinnedWhenRenamed() async throws {
        let (store, _, elsewhere) = try makeStore()
        let out = try MarkupFixture.write(MarkupFixture.textPDF(["Out"]), named: "Out.pdf", in: elsewhere)
        try await store.open([out])
        let item = try #require(store.items.first { $0.name == "Out" })
        store.pin(item)

        try FileManager.default.moveItem(at: out, to: elsewhere.appending(path: "Renamed.pdf"))
        await store.refresh()
        #expect(store.pinnedItems(in: store.items).map(\.name) == ["Renamed"])

        await store.forget(store.items)
        #expect(store.pinned.isEmpty, "removing the file from PDFoundry drops its pin")
    }
    #endif
}

/// Background saves keep the app alive until they are on disk, stop starting new writes when time runs out, and
/// show a failed write the same way as before; the next edit tries again.
@MainActor
struct BackgroundSaveTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("BackgroundSaveTests")
    }

    /// Stands in for UIApplication's background tasks.
    final class FakeGuard: BackgroundGuard {
        var begun = 0
        var ended = 0
        var expireAtBegin = false

        func begin(onExpire: @escaping @MainActor () -> Void) -> BackgroundToken {
            begun += 1
            let token = BackgroundToken { [weak self] in self?.ended += 1 }
            if expireAtBegin { onExpire() }
            return token
        }
    }

    private func open() async throws -> (ReaderModel, URL, FakeGuard) {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["First page", "Second page"]), named: "Doc.pdf", in: folder)
        let (model, _) = await MarkupFixture.open(url, savesInBackground: true)
        model.recovery = Recovery(folder: folder.appending(path: "Recovery"))
        let fake = FakeGuard()
        model.backgroundGuard = fake
        return (model, url, fake)
    }

    private func sign(_ model: ReaderModel, y: CGFloat) {
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(x: 80, y: y, width: 150, height: 60))
    }

    private func saved(_ url: URL) -> Int { PDFDocument(url: url)?.page(at: 0)?.annotations.count ?? -1 }

    #if os(iOS) // view positions: on the Mac the PDFView's y axis points up, so these land elsewhere
    @Test func everyBackgroundWriteRunsInsideABackgroundTask() async throws {
        let (model, url, fake) = try await open()
        sign(model, y: 150)
        sign(model, y: 250)
        await model.saved()
        #expect(saved(url) == 2)
        #expect(fake.begun >= 1)
        #expect(fake.begun == fake.ended, "every task is ended")
    }
    #endif

    #if os(iOS) // view positions: on the Mac the PDFView's y axis points up, so these land elsewhere
    @Test func whenTimeRunsOutNoNewWriteStartsAndForegroundCarriesOn() async throws {
        let (model, url, fake) = try await open()
        fake.expireAtBegin = true
        sign(model, y: 150)
        await model.saved()
        #expect(saved(url) == 0, "no write is started once the system says time is up")
        #expect(fake.begun == fake.ended)

        fake.expireAtBegin = false
        model.flushSaves() // back in the foreground
        await model.saved()
        #expect(saved(url) == 1, "the waiting edit is written")
        #expect(fake.begun == fake.ended)
    }
    #endif

    #if os(iOS) // view positions: on the Mac the PDFView's y axis points up, so these land elsewhere
    @Test func aFailedBackgroundWriteShowsTheErrorAndTheNextEditRetries() async throws {
        let (model, url, fake) = try await open()
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        sign(model, y: 150)
        await model.saved()
        #expect(model.errorMessage == "This file can't be changed where it is. You can save a copy in PDFoundry instead.")
        #expect(model.saveProblem == nil, "not a conflict: saving isn't paused")
        #expect(saved(url) == 0)

        model.errorMessage = nil
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        sign(model, y: 250)
        await model.saved()
        #expect(saved(url) == 2, "the next edit writes everything")
        #expect(model.errorMessage == nil)
        #expect(fake.begun == fake.ended)
    }
    #endif

    @Test func aConflictInTheBackgroundShowsTheDialog() async throws {
        let (model, url, _) = try await open()
        try MarkupFixture.textPDF(["Changed elsewhere"]).write(to: url)
        sign(model, y: 150)
        await model.saved()
        #expect(model.saveProblem == .changedElsewhere)
        #expect(model.showSaveProblem)
    }
}
