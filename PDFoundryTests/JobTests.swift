import PDFKit
import Testing
import UIKit
@testable import PDFoundry

/// Long work: cancelling it leaves nothing behind, and documents in folders belong to the library.
@MainActor
struct JobTests {
    private let folder: URL
    private let library: URL

    init() throws {
        folder = try MarkupFixture.folder("JobTests")
        library = folder.appending(path: "Library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    }

    private func makeStore() -> DocumentStore {
        DocumentStore(directory: library, linksFile: folder.appending(path: "opened.json"), copyRoots: [folder], pinsFile: folder.appending(path: "pins.json"))
    }

    private func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: library.path).sorted() }

    private func picture(_ size: CGSize, orientation: UIImage.Orientation = .up) -> UIImage {
        let image = ImageRenderer.image(size: size, scale: 1, opaque: true) { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height / 2))
        }
        return UIImage(cgImage: image.cgImage!, scale: 1, orientation: orientation)
    }

    // MARK: Cancel

    @Test func aCancelledSplitLeavesNoParts() async throws {
        let store = makeStore()
        let source = try MarkupFixture.write(MarkupFixture.textPDF((1...60).map { "Page \($0)" }), named: "Long.pdf", in: folder)
        let task = Task { try await store.split(source, into: PageRanges.every(1, pageCount: 60), password: nil) }
        while try files().count < 3 { try await Task.sleep(for: .milliseconds(1)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try files().isEmpty && store.items.isEmpty)
    }

    @Test func cancelledWorkWritesNothing() async throws {
        let store = makeStore()
        let data = MarkupFixture.textPDF(["One", "Two"])
        let source = try MarkupFixture.write(data, named: "Two.pdf", in: library)
        await store.refresh()
        let items = store.items + store.items
        func cancelled<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async {
            let task = Task { @MainActor in
                withUnsafeCurrentTask { $0?.cancel() }
                return try await work()
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        await cancelled { try await store.extractPages(from: source, pages: [0]) }
        await cancelled { try await store.merge(items, named: "Both", deleteOriginals: true) }
        await cancelled { try await ExportImages.run(data, pages: [0, 1], png: true, dpi: 72, baseName: "Two") }
        await cancelled { try await store.createFromScan(pageCount: 2) { _ in UIImage() } }
        #expect(try files() == ["Two.pdf"], "the originals are still there and nothing was added")
    }

    @Test func aJobReportsFailuresButNotCancelling() async throws {
        let job = Job()
        var failures = 0
        job.run("Work") { _ in throw PDFoundryError.writeFailed } failed: { _ in failures += 1 }
        while job.isRunning { await Task.yield() }
        #expect(failures == 1)
        job.run("Work") { _ in try await Task.sleep(for: .seconds(60)) } failed: { _ in failures += 1 }
        #expect(job.isRunning)
        job.cancel()
        while job.isRunning { await Task.yield() }
        #expect(failures == 1)
        job.progress(2, 40)
        #expect(job.step?.number == 3 && job.step?.total == 40)
    }

    // MARK: Pictures

    @Test func scannedPagesAreReadOneAtATimeAndSaved() async throws {
        let store = makeStore()
        let page = picture(CGSize(width: 600, height: 800))
        var asked: [Int] = [], told: [Int] = []
        let url = try await store.createFromScan(pageCount: 3) { done, _ in told.append(done) } page: { asked.append($0); return page }
        #expect(asked == [0, 1, 2] && told == [0, 1, 2])
        #expect(PDFDocument(url: url)?.pageCount == 3 && store.items.count == 1)
        let left = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
        #expect(!left.contains { $0.hasPrefix("New-") })
    }

    @Test func aJPEGGoesInAsItIsAndUpright() async throws {
        // Turned by its orientation, as phone photos are: the dark quarter, top left in the pixels, shows top right.
        let photo = picture(CGSize(width: 800, height: 600), orientation: .right)
        let jpeg = try #require(photo.jpegData(compressionQuality: 0.8))
        let result = try await makeStore().createFromPictures(count: 1) { _ in jpeg }
        let data = try Data(contentsOf: result.url)
        let image = try #require(ImageObjects.find(in: data).first)
        #expect(image.filter == "DCTDecode" && image.width == 800 && image.height == 600)
        let page = try #require(PDFDocument(data: data)?.page(at: 0))
        let size = page.bounds(for: .mediaBox).size
        #expect(abs(size.width - 595) < 0.1 && abs(size.height - 595.0 * 800 / 600) < 0.1)
        let shown = try #require(PageImage.image(of: page, dpi: 72))
        let centre = try #require(MarkupFixture.darkCentre(shown))
        #expect(abs(centre.x - 0.75) < 0.02 && abs(centre.y - 0.25) < 0.02, "\(centre)")
    }

    // MARK: Folders

    @Test func documentsInFoldersAreListedAndOpenedWhereTheyAre() async throws {
        let store = makeStore()
        let invoices = library.appending(path: "Invoices/2026")
        for place in [invoices, library.appending(path: ".Trash"), library.appending(path: "Inbox")] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        }
        let march = try MarkupFixture.write(MarkupFixture.textPDF(["March"]), named: "March.pdf", in: invoices)
        _ = try MarkupFixture.write(MarkupFixture.textPDF(["Deleted"]), named: "Deleted.pdf", in: library.appending(path: ".Trash"))
        let mail = try MarkupFixture.write(MarkupFixture.textPDF(["Mail"]), named: "Mail.pdf", in: library.appending(path: "Inbox"))

        let opened = try await store.open([march])
        #expect(opened.map(\.standardizedFileURL) == [march.standardizedFileURL], "no second copy")
        #expect(store.items.map(\.name) == ["March"])
        let item = try #require(store.items.first)
        #expect(!item.isExternal && item.place == "PDFoundry › Invoices › 2026")
        #expect(DocumentStore.place(of: march, library: library) == "PDFoundry › Invoices › 2026")
        #expect(DocumentStore.place(of: library.appending(path: "A.pdf"), library: library) == "PDFoundry")

        // A hand-over is still copied out of the Inbox.
        #expect(try await store.open([mail]).first?.deletingLastPathComponent().standardizedFileURL == library.standardizedFileURL)

        store.pin(item)
        try await store.rename(item, to: "April")
        #expect(FileManager.default.fileExists(atPath: invoices.appending(path: "April.pdf").path), "it stays in its folder")
        let renamed = try #require(store.items.first { $0.name == "April" })
        #expect(store.isPinned(renamed))
        try await store.duplicate(renamed)
        #expect(FileManager.default.fileExists(atPath: invoices.appending(path: "April copy.pdf").path))
    }
}
