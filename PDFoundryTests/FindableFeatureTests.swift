import PDFKit
import Photos
import SwiftUI
import Testing
import UIKit
@testable import PDFoundry

/// Every feature is on screen under its own name, and a feature that can't be used says why instead of disappearing.
@MainActor
struct FindableFeatureTests {
    private func bar(_ mode: ReaderModel.ToolMode) -> [String] {
        let model = ReaderModel(url: URL(filePath: "/tmp/None.pdf"))
        model.toolMode = mode
        return ModeBar(model: model, onPages: {}, onText: {}, onSignature: {}, onInitials: {}, onDate: {}).titles
    }

    @Test func noToolIsFoldedAway() {
        #expect(bar(.none) == ["Markup", "Fill & Sign", "Pages"])
        #expect(bar(.markup) == ["Highlight", "Underline", "Strikethrough", "Text", "Draw", "Shapes", "Comment", "Redact"])
        #expect(bar(.fillSign) == ["Signature", "Initials", "Text", "Date", "Check", "Cross"])
    }

    /// The bar fits the narrowest iPhone at every text size it grows to, so no title is cut.
    @Test(arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility5], [ReaderModel.ToolMode.none, .markup, .fillSign, .redact])
    func theBarFitsASmallPhone(size: DynamicTypeSize, mode: ReaderModel.ToolMode) {
        let model = ReaderModel(url: URL(filePath: "/tmp/None.pdf"))
        model.toolMode = mode
        let bar = ModeBar(model: model, onPages: {}, onText: {}, onSignature: {}, onInitials: {}, onDate: {})
        let fitted = UIHostingController(rootView: bar.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 375, height: 667))
        #expect(fitted.width <= 375, "\(fitted)")
        #expect(fitted.height < 334, "less than half the screen: \(fitted)")
    }

    /// iPad has the room for one row beside the round buttons.
    @Test func theBarIsOneRowOnIPad() {
        let model = ReaderModel(url: URL(filePath: "/tmp/None.pdf"))
        model.toolMode = .markup
        let bar = ModeBar(model: model, onPages: {}, onText: {}, onSignature: {}, onInitials: {}, onDate: {})
        #expect(UIHostingController(rootView: bar).sizeThatFits(in: CGSize(width: 1032, height: 1376)).height < 80)
    }

    @Test func scanSaysWhyItCantStart() {
        #expect(ScanProblem.find(isSupported: true, isBlocked: false) == nil)
        #expect(ScanProblem.find(isSupported: true, isBlocked: true) == .cameraOff)
        #expect(ScanProblem.find(isSupported: false, isBlocked: false) == .unsupported)
        #expect(ScanProblem.find(isSupported: false, isBlocked: true) == .unsupported, "Settings can't help there")
        #expect(ScanProblem.unsupported.message.contains("Create from Photos"))
    }

    @Test func onlyARefusedPhotoSaveIsExplained() {
        #expect(ExportImagesView.wasRefused(.saveToCameraRoll, completed: false, status: .denied))
        #expect(!ExportImagesView.wasRefused(.saveToCameraRoll, completed: true, status: .authorized))
        #expect(!ExportImagesView.wasRefused(.copyToPasteboard, completed: false, status: .denied))
        #expect(!ExportImagesView.wasRefused(nil, completed: false, status: .denied))
    }

    // MARK: The sample document

    private func guide() throws -> PDFDocument {
        let data = try WelcomeGuide.data()
        let document = try #require(PDFDocument(data: data))
        FormFields.repair(document)
        return document
    }

    @Test func theGuideHasATableOfContents() throws {
        let document = try guide()
        let root = try #require(document.outlineRoot)
        let entries = (0..<root.numberOfChildren).compactMap { root.child(at: $0) }
        #expect(entries.map(\.label) == WelcomeGuide.chapters)
        #expect(entries.compactMap { $0.destination?.page.map(document.index(for:)) } == [0, 1, 2, 3])
        #expect(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Welcome to PDFoundry")
    }

    @Test func theGuideHasAFormThatKeepsItsValues() throws {
        let document = try guide()
        let fields = FormFields.widgets(in: document)
        #expect(fields.compactMap(\.fieldName) == ["Full name", "City", "I have tried the form"])
        #expect(FormFields.set(fields[0], value: .text("Ada")))
        #expect(FormFields.set(fields[2], value: .on(true)))
        let data = try #require(document.dataRepresentation())
        let again = try #require(PDFDocument(data: data))
        FormFields.repair(again)
        let saved = FormFields.widgets(in: again)
        #expect(saved.first.flatMap(FormFields.value(of:)) == .text("Ada"))
        #expect(FormFields.value(of: saved[2]) == .on(true))
        let signature = again.page(at: 2)?.annotations.filter(FormFields.isSignatureField) ?? []
        #expect(signature.count == 1 && signature.first?.isReadOnly == false)
    }

    /// The review notes say that links can be tried on the sample.
    @Test func theGuideHasALinkToAPageAndOneToTheWeb() throws {
        let document = try guide()
        let links = try #require(document.page(at: 2)).annotations.filter { $0.type == "Link" }
        #expect(links.count == 2)
        let pages = links.compactMap { ($0.destination ?? ($0.action as? PDFActionGoTo)?.destination)?.page.map(document.index(for:)) }
        #expect(pages == [0])
        #expect(links.compactMap { $0.url ?? ($0.action as? PDFActionURL)?.url } == [AppInfo.website])
    }

    @Test func onlyTheScannedPageNeedsMakeSearchable() throws {
        let document = try guide()
        #expect(document.pageCount == 4)
        #expect((0..<4).map { !(document.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == [true, true, true, false])
        #expect(document.findString(WelcomeGuide.scannedWord, withOptions: .caseInsensitive).isEmpty)
        #expect(try WelcomeGuide.data().count < 600_000)
    }

    /// PDFKit adds the words it reads in a picture to a page that is on screen, in memory only. Make Searchable must
    /// still offer that page, and put the words in the file.
    @Test func aScannedPageOnScreenCanStillBeMadeSearchable() async throws {
        let url = URL.temporaryDirectory.appending(path: "Shown-\(UUID().uuidString).pdf")
        try WelcomeGuide.data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let (model, _) = await MarkupFixture.open(url)
        let document = try #require(model.document)

        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let view = PDFView(frame: window.bounds)
        view.autoScales = true
        let host = UIViewController()
        host.view = view
        window.rootViewController = host
        window.makeKeyAndVisible()
        view.document = document
        let scanned = try #require(document.page(at: 3))
        view.go(to: scanned)
        // Until PDFKit has read the picture; where it doesn't, the test still holds.
        for _ in 0..<50 where (scanned.string ?? "").isEmpty { try await Task.sleep(for: .milliseconds(100)) }

        #expect(await model.countPagesNeedingText() == 1)
        guard VisionText.works else { return }
        #expect(try await model.makeSearchable { _, _ in } == 1)
        #expect(await model.countPagesNeedingText() == 0)
        let saved = try #require(PDFDocument(url: url))
        #expect(saved.findString(WelcomeGuide.scannedWord, withOptions: .caseInsensitive).count == 1)
    }

    /// Where each entry of the file's table of contents leads.
    private func chapters(at url: URL) throws -> [Int] {
        let document = try #require(PDFDocument(url: url))
        let root = try #require(document.outlineRoot)
        return (0..<root.numberOfChildren).compactMap { root.child(at: $0)?.destination?.page.map(document.index(for:)) }
    }

    @Test func contentsStillLeadToAReplacedPage() async throws {
        let url = URL.temporaryDirectory.appending(path: "Contents-\(UUID().uuidString).pdf")
        try WelcomeGuide.data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let (model, _) = await MarkupFixture.open(url)
        let document = try #require(model.document)
        // Two pages replaced, as Redact and Make Searchable do.
        for index in [1, 3] {
            let old = try #require(document.page(at: index))
            let new = try #require(old.copy() as? PDFPage)
            model.replacePages([.init(old: old, new: new)])
        }
        #expect(model.outline.map(\.pageIndex) == [0, 1, 2, 3])
        #expect(try chapters(at: url) == [0, 1, 2, 3])
        model.undo()
        model.undo()
        #expect(model.outline.map(\.pageIndex) == [0, 1, 2, 3])
        #expect(try chapters(at: url) == [0, 1, 2, 3])
    }

    /// The guide names the buttons as they are.
    @Test func theGuideUsesTheNamesOnTheButtons() throws {
        let text = (try guide().string ?? "").replacingOccurrences(of: "\n", with: " ")
        for name in ["Markup", "Fill & Sign", "Pages", "Highlight", "Shapes", "Comment", "Redact", "Contents", "Document Info",
                     "Make Searchable", "Page Numbers", "Watermark", "Protect with Password", "Revert to Original",
                     "Scan Document", "Create from Photos", "Open from Files"] {
            #expect(text.contains(name), "\(name)")
        }
        #expect(!text.contains("toolbar"))
    }
}
