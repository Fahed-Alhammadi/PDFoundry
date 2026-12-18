import CryptoKit
import PDFKit
import Testing
#if os(iOS)
import UIKit
#else
import AppKit
#endif
@testable import PDFoundry

/// A model whose host does the saving (the Mac's NSDocument): edits call `onEdit`, and the model never writes the
/// file itself.
@MainActor
struct HostSaveTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("HostSaveTests")
    }

    /// Counts the edits the model reports to its host.
    private final class EditCounter {
        var count = 0
    }

    private func hash(_ url: URL) throws -> SHA256.Digest {
        SHA256.hash(data: try Data(contentsOf: url))
    }

    /// A real PDFView showing the model's document, as the reader does.
    private func show(_ model: ReaderModel) -> PDFView {
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        view.autoScales = true
        view.document = model.document
        #if os(iOS)
        view.layoutIfNeeded()
        #else
        view.layoutSubtreeIfNeeded()
        #endif
        model.pdfView = view
        return view
    }

    /// Highlights `word` on the first page, as a long press and the Highlight button do.
    private func highlight(_ word: String, in model: ReaderModel, view: PDFView) throws {
        let page = try #require(model.document?.page(at: 0))
        let text = page.string ?? ""
        let range = try #require(text.range(of: word))
        view.currentSelection = page.selection(for: NSRange(range, in: text))
        model.hasSelection = true
        model.markup(.highlight, color: .yellow)
    }

    private func highlights(in data: Data?, password: String? = nil) throws -> Int {
        let document = try #require(data.flatMap(PDFDocument.init(data:)))
        if let password { #expect(document.unlock(withPassword: password)) }
        return (0..<document.pageCount).reduce(0) { sum, index in
            sum + (document.page(at: index)?.annotations.filter { $0.type == "Highlight" }.count ?? 0)
        }
    }

    @Test func hostEditCallsOnEditAndLeavesFileAlone() async throws {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["Quarterly report"]), named: "Report.pdf", in: folder)
        let before = try hash(url)
        let edits = EditCounter()
        let model = ReaderModel(url: url, target: .host(onEdit: { edits.count += 1 }))
        await model.load()
        let view = show(model)

        try highlight("Quarterly", in: model, view: view)
        await model.saved()

        #expect(edits.count == 1)
        #expect(try hash(url) == before, "the model never writes the file itself")
        #expect(try highlights(in: model.documentData()) == 1)
    }

    @Test func hostDocumentDataKeepsPassword() throws {
        let password = "open-me"
        let plain = try #require(PDFDocument(data: MarkupFixture.textPDF(["Quarterly report"])))
        let encrypted = try #require(plain.dataRepresentation(options: PDFOperations.writeOptions(password: password)))
        let url = try MarkupFixture.write(encrypted, named: "Secret.pdf", in: folder)
        let before = try hash(url)
        let document = try #require(PDFDocument(data: encrypted))
        #expect(document.unlock(withPassword: password))

        let edits = EditCounter()
        let model = ReaderModel(document: document, url: url, password: password, target: .host(onEdit: { edits.count += 1 }))
        #expect(!model.isLoading)
        #expect(model.canEdit)
        let view = show(model)
        try highlight("Quarterly", in: model, view: view)

        #expect(edits.count == 1)
        #expect(try hash(url) == before)
        let saved = try #require(model.documentData())
        let reread = try #require(PDFDocument(data: saved))
        #expect(reread.isEncrypted == true)
        #expect(reread.isLocked)
        #expect(reread.unlock(withPassword: password))
        #expect(try highlights(in: saved, password: password) == 1)
    }

    @Test func undoCallsOnEditToo() async throws {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["Quarterly report"]), named: "Report.pdf", in: folder)
        let before = try hash(url)
        let edits = EditCounter()
        let model = ReaderModel(url: url, target: .host(onEdit: { edits.count += 1 }))
        await model.load()
        let view = show(model)

        try highlight("Quarterly", in: model, view: view)
        #expect(edits.count == 1)
        model.undo()

        #expect(edits.count == 2)
        #expect(!model.canUndo)
        #expect(try highlights(in: model.documentData()) == 0)
        await model.saved()
        #expect(try hash(url) == before)
    }

    @Test func redoCallsOnEditToo() async throws {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["Quarterly report"]), named: "Report.pdf", in: folder)
        let edits = EditCounter()
        let model = ReaderModel(url: url, target: .host(onEdit: { edits.count += 1 }))
        await model.load()
        let view = show(model)

        try highlight("Quarterly", in: model, view: view)
        model.undo()
        #expect(edits.count == 2)
        model.redo()

        #expect(edits.count == 3)
        #expect(model.canUndo)
        #expect(!model.canRedo)
        #expect(try highlights(in: model.documentData()) == 1)
    }

    /// The host may hand over a document it has not unlocked yet: the init unlocks it with the password.
    @Test func lockedDocumentIsUnlockedWithTheOwnerPassword() throws {
        let password = "open-me"
        let plain = try #require(PDFDocument(data: MarkupFixture.textPDF(["Quarterly report"])))
        let encrypted = try #require(plain.dataRepresentation(options: PDFOperations.writeOptions(password: password)))
        let url = try MarkupFixture.write(encrypted, named: "Secret.pdf", in: folder)
        let document = try #require(PDFDocument(data: encrypted))
        #expect(document.isLocked)

        let model = ReaderModel(document: document, url: url, password: password, target: .host(onEdit: {}))

        #expect(!model.isLocked)
        #expect(model.isProtected)
        #expect(model.canEdit)
        let saved = try #require(model.documentData())
        let reread = try #require(PDFDocument(data: saved))
        #expect(reread.isLocked)
        #expect(reread.unlock(withPassword: password))
    }
}
