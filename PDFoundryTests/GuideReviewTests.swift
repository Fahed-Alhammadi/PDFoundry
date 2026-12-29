import Foundation
import PDFKit
import Testing
import UIKit
@testable import PDFoundry

/// The problems found in the review of 2026-12-22: giant pages from photos, a crash on damaged files, and things
/// that went wrong without a word.
@MainActor
struct GuideReviewTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "GuideReview-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func picture(_ width: CGFloat, _ height: CGFloat) -> UIImage {
        ImageRenderer.image(size: CGSize(width: width, height: height), scale: 1, opaque: true) { context in
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(UIColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        }
    }

    // MARK: Pages made from pictures

    @Test(arguments: [(4032.0, 3024.0), (3024.0, 4032.0), (1000.0, 6000.0)])
    func aPagePictureIsNoLargerThanPaperAndKeepsItsShape(width: Double, height: Double) async throws {
        let document = try #require(PDFDocument(url: try await MarkupFixture.picturePDF([picture(width, height)], in: folder())))
        let page = try #require(document.page(at: 0))
        let size = page.bounds(for: .mediaBox).size
        #expect(max(size.width, size.height) <= 842.5 && min(size.width, size.height) <= 595.5)
        #expect(abs(size.width / size.height - width / height) < 0.01)
        // The picture fills the page: its dark quarter is at the top left, the opposite corner is white.
        let shown = try #require(PageImage.image(of: page, dpi: 72))
        #expect(shown.width == Int(size.width.rounded()) && UIImage(cgImage: shown).hasDarkPixel(
            inPageRect: CGRect(x: 2, y: size.height - 12, width: 10, height: 10), page: page))
        #expect(!UIImage(cgImage: shown).hasDarkPixel(inPageRect: CGRect(x: size.width - 12, y: 2, width: 10, height: 10), page: page))
    }

    @Test func thePictureKeepsItsPixels() async throws {
        let url = try await MarkupFixture.picturePDF([picture(2400, 1800)], in: folder())
        let images = ImageObjects.find(in: try Data(contentsOf: url))
        #expect(images.map(\.width) == [2400] && images.map(\.height) == [1800])
    }

    @Test func aSmallPictureIsNotEnlarged() {
        #expect(PDFOperations.pageSize(forPicture: CGSize(width: 300, height: 200)) == CGSize(width: 300, height: 200))
    }

    @Test func aHugePageIsDrawnAtALowerResolution() {
        #expect(PageImage.dpi(300, for: CGSize(width: 612, height: 792)) == 300)
        #expect(PageImage.dpi(300, for: CGSize(width: 842, height: 1191)) == 300, "A3")
        let photo = CGSize(width: 4032, height: 3024)
        let dpi = PageImage.dpi(300, for: photo)
        #expect(photo.width * dpi / 72 * photo.height * dpi / 72 <= PageImage.maximumPixels && dpi > 100)
    }

    // MARK: Damaged files

    @Test func anEndlessObjectNumberDoesNotStopTheApp() {
        for text in ["1 12345678901234567890123 obj\n<<>>\nendobj", "12345678901234567890123 0 obj\n<<>>\nendobj"] {
            #expect(ImageObjects.latestObjects(in: Data(text.utf8)).isEmpty)
        }
        #expect(ImageObjects.latestObjects(in: Data("\n7 0 obj\n<<>>\nendobj".utf8)).keys.sorted() == [7])
    }

    @Test(arguments: ["4000000000", "9223372036854775807", "0"])
    func aPictureClaimingAnImpossibleSizeIsLeftAlone(side: String) throws {
        let packed = try (Data(repeating: 7, count: 64) as NSData).compressed(using: .zlib) as Data
        var data = Data("1 0 obj\n<< /Subtype /Image /Width \(side) /Height \(side) /BitsPerComponent 8 /ColorSpace /DeviceRGB /Filter /FlateDecode /Length \(packed.count + 2) >>\nstream\n".utf8)
        data.append(contentsOf: [0x78, 0x9C])
        data.append(packed)
        data.append(Data("\nendstream\nendobj\n".utf8))
        #expect(ImageObjects.find(in: data).isEmpty)
    }

    // MARK: Redact

    @Test func aPageThatCannotBeRedactedIsNeverPassedOff() async throws {
        let url = try await MarkupFixture.picturePDF([picture(300, 400), picture(300, 400)], in: folder())
        let before = try Data(contentsOf: url)
        let model = ReaderModel(url: url, savesInBackground: false)
        await model.load()
        model.beginRedaction()
        model.addRedaction(CGRect(x: 10, y: 10, width: 50, height: 50), page: 0)
        model.addRedaction(CGRect(x: 10, y: 10, width: 50, height: 50), page: 1)

        // The second page's picture can't be made.
        #expect(await !model.applyRedactions { Array(try await Redaction.replacements(in: $0, password: $1, boxes: $2, progress: $3).prefix(1)) })
        #expect(model.redactionFailed && model.pendingRedactionCount == 2 && !model.canUndo)
        #expect(try Data(contentsOf: url) == before, "nothing is written")

        model.redactionFailed = false
        #expect(await model.applyRedactions())
        #expect(!model.redactionFailed && model.pendingRedactionCount == 0 && model.canUndo)
    }

    // MARK: Photos and scans

    @Test func photosThatCannotBeReadAreCounted() async throws {
        let library = try folder()
        let store = DocumentStore(directory: library, linksFile: library.appending(path: "links.json"), copyRoots: [],
                                  pinsFile: library.appending(path: "pins.json"))
        let good = try #require(picture(300, 400).pngData())
        let all = try await store.createFromPictures(count: 2) { _ in good }
        #expect(all.skipped == 0 && all.notice == nil)
        let some = try await store.createFromPictures(count: 4) { [good, nil, Data("not a picture".utf8), good][$0] }
        #expect(some.skipped == 2 && some.notice == "2 photos couldn't be read, so they aren't in the new PDF.")
        #expect(PDFDocument(url: some.url)?.pageCount == 2)
        let count = store.items.count
        await #expect(throws: PDFoundryError.unreadableImage) { try await store.createFromPictures(count: 1) { _ in nil } }
        #expect(store.items.count == count, "no empty document is made")
    }

    @Test func aFailedScanIsSaidOnce() {
        var failed = true
        // The simulator has no document camera, which is said first.
        #expect(ScanProblem.after(failed: &failed) == .unsupported || ScanProblem.after(failed: &failed) == nil)
        #expect(!failed)
        #expect(!ScanProblem.failed.title.isEmpty && !ScanProblem.failed.message.isEmpty)
    }

    // MARK: Temporary copies

    @Test func sharedCopiesAreRemoved() throws {
        let root = try folder()
        let manager = FileManager.default
        for name in ["Share-1", "Export-2", "Other"] {
            try manager.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: root.appending(path: name + "/File.pdf"))
        }
        TemporaryFiles.remove(root.appending(path: "Other/File.pdf"))
        TemporaryFiles.remove(root.appending(path: "Share-1/File.pdf"))
        #expect(try manager.contentsOfDirectory(atPath: root.path).sorted() == ["Export-2", "Other"])
        TemporaryFiles.sweep(root)
        #expect(try manager.contentsOfDirectory(atPath: root.path) == ["Other"], "only PDFoundry's own copies go")
    }
}
