import PDFKit
import Testing
import UIKit
@testable import PDFoundry

/// Library cards and selection, and moving and adding pages in the Pages sheet.
@MainActor
struct LibraryAndPagesTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("LibraryAndPagesTests")
    }

    private func item(_ url: URL, locked: Bool = false) -> PDFItem {
        PDFItem(url: url, name: url.deletingPathExtension().lastPathComponent, pageCount: 1, size: 1, modified: .now, isLocked: locked)
    }

    @Test func aLockedDocumentHasNoPicture() async throws {
        let url = folder.appending(path: "Locked.pdf")
        let document = try #require(PDFDocument(data: MarkupFixture.textPDF(["Secret"])))
        #expect(document.write(to: url, withOptions: PDFOperations.writeOptions(password: "pw")))
        #expect(await Thumbnailer.thumbnail(for: item(url, locked: true), scale: 2) == nil)
        let open = try MarkupFixture.write(MarkupFixture.textPDF(["Open"]), named: "Open.pdf", in: folder)
        #expect(await Thumbnailer.thumbnail(for: item(open), scale: 2) != nil)
    }

    @Test func whatASearchHidesStaysSelected() throws {
        let items = ["A", "B", "C"].map { item(folder.appending(path: "\($0).pdf")) }
        let ticked: Set<URL> = [items[0].url, items[2].url]
        #expect(LibraryView.selected(ticked, in: items).map(\.name) == ["A", "C"])
        #expect(LibraryView.selected(ticked, in: [items[1]]).isEmpty, "a document that is gone doesn't count")
    }

    @Test func aFileOpenedInPlaceIsSharedAsACopy() async throws {
        let store = DocumentStore(directory: folder, linksFile: folder.appending(path: "opened.json"), copyRoots: [], pinsFile: folder.appending(path: "pins.json"))
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["Out"]), named: "Out.pdf", in: folder)
        var outside = item(url)
        #expect(try await store.shareableFile(for: outside) == url)
        outside.location = "iCloud Drive"
        let copy = try await store.shareableFile(for: outside)
        #expect(copy != url && copy.lastPathComponent == "Out.pdf")
        #expect(try Data(contentsOf: copy) == Data(contentsOf: url))
        TemporaryFiles.remove(copy)
        #expect(!FileManager.default.fileExists(atPath: copy.path) && FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Pages

    private func words(_ document: PDFDocument?) -> [String] {
        guard let document else { return [] }
        return (0..<document.pageCount).map { (document.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private func open(_ words: [String], name: String = "Doc.pdf") async throws -> (ReaderModel, URL) {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(words), named: name, in: folder)
        return (await MarkupFixture.open(url).0, url)
    }

    @Test func pagesMoveTogetherToANumber() async throws {
        let (model, url) = try await open(["1", "2", "3", "4", "5", "6"])
        model.movePages([1, 2], toPage: 5)
        #expect(words(PDFDocument(url: url)) == ["1", "4", "5", "6", "2", "3"])
        model.undo()
        #expect(words(PDFDocument(url: url)) == ["1", "2", "3", "4", "5", "6"])
        model.movePages([5, 3], toPage: 1)
        #expect(words(PDFDocument(url: url)) == ["4", "6", "1", "2", "3", "5"], "in the order of the document")
        model.movePages([0], toPage: 99)
        #expect(words(PDFDocument(url: url)) == ["6", "1", "2", "3", "5", "4"])
    }

    @Test func pagesOfAnotherPDFAreAddedWithTheirLinks() async throws {
        let (model, url) = try await open(["1", "2"])
        do {
            // The other document goes away once its pages are added.
            let other = try #require(PDFDocument(data: MarkupFixture.textPDF(["A", "B", "C"])))
            let link = PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 100, height: 20), forType: .link, withProperties: nil)
            link.destination = PDFDestination(page: try #require(other.page(at: 2)), at: CGPoint(x: 0, y: 792))
            other.page(at: 0)?.addAnnotation(link)
            #expect(try model.insertPages(of: other, at: 1) == 3)
        }
        func target(_ document: PDFDocument?) -> Int? {
            guard let document, let link = document.page(at: 1)?.annotations.first(where: { $0.type == "Link" }),
                  let page = PDFOperations.linkDestination(of: link)?.page else { return nil }
            return document.index(for: page)
        }
        #expect(words(PDFDocument(url: url)) == ["1", "A", "B", "C", "2"])
        #expect(target(PDFDocument(url: url)) == 3)
        model.undo()
        #expect(words(PDFDocument(url: url)) == ["1", "2"])
        model.redo()
        #expect(words(PDFDocument(url: url)) == ["1", "A", "B", "C", "2"])
        #expect(target(PDFDocument(url: url)) == 3, "also after Undo and Redo")
    }

    @Test func linksStillLeadToAReplacedPage() async throws {
        // Its first page has a link to the third.
        let url = try MarkupFixture.write(PageChangeTests.tangled(), named: "Tangled.pdf", in: folder)
        let (model, _) = await MarkupFixture.open(url)
        func target() -> Int? {
            guard let saved = PDFDocument(url: url), let link = saved.page(at: 0)?.annotations.last(where: { $0.type == "Link" }),
                  let page = PDFOperations.linkDestination(of: link)?.page else { return nil }
            return saved.index(for: page)
        }
        #expect(target() == 2)
        let old = try #require(model.document?.page(at: 2)), new = try #require(old.copy() as? PDFPage)
        model.replacePages([.init(old: old, new: new)])
        #expect(target() == 2)
        model.undo()
        #expect(target() == 2)
        model.redo()
        #expect(target() == 2)
    }

    @Test func thumbnailsAreDrawnFromTheDocumentAsItIsNow() async throws {
        let (model, _) = try await open(["1", "2"])
        model.rotatePages([1], by: 90)
        let renderer = try #require(model.pageRenderer())
        let first = try #require(await renderer.thumbnail(at: 0)), second = try #require(await renderer.thumbnail(at: 1))
        #expect(first.size.height > first.size.width && second.size.width > second.size.height)
    }
}
