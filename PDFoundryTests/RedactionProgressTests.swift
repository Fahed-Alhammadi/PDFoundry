import Foundation
import PDFKit
import Testing
import UIKit
@testable import PDFoundry

/// Redacting many pages: made away from the main thread with progress and Cancel, all of them or none, and nothing else
/// changes the document meanwhile.
@MainActor
struct RedactionProgressTests {
    private let folder: URL

    init() throws {
        folder = try MarkupFixture.folder("RedactionProgressTests")
    }

    /// `count` pages, each with one box waiting.
    private func waiting(_ count: Int, password: String? = nil) async throws -> (ReaderModel, URL) {
        let data = MarkupFixture.textPDF((1...count).map { "SECRET page \($0)" })
        let url = try MarkupFixture.write(data, named: "Pages.pdf", in: folder)
        if let password {
            let plain = try #require(PDFDocument(data: data))
            #expect(plain.write(to: url, withOptions: PDFOperations.writeOptions(password: password)))
        }
        let (model, _) = await MarkupFixture.open(url, password: password)
        model.toolMode = .redact
        for page in 0..<count { model.addRedaction(CGRect(x: 80, y: 660, width: 200, height: 40), page: page) }
        return (model, url)
    }

    @Test func theScreenStaysLiveWhilePagesAreMade() async throws {
        let (model, url) = try await waiting(6)
        var turns = 0, seen: [Int] = [], totals: Set<Int> = []
        let screen = Task {
            while !Task.isCancelled {
                if let progress = model.redactionProgress {
                    turns += 1
                    if seen.last != progress.done { seen.append(progress.done) }
                    totals.insert(progress.total)
                }
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        await Task.yield()
        #expect(await model.applyRedactions())
        screen.cancel()

        #expect(turns > 20, "the main thread had \(turns) turns")
        #expect(seen.count >= 4 && seen == seen.sorted() && totals == [6], "\(seen)")
        #expect(!model.isRedacting && model.pendingRedactionCount == 0)
        #expect(!RedactionTests.contains("SECRET", inFile: try Data(contentsOf: url)))
        // One Undo step for all pages.
        model.undo()
        #expect(!model.canUndo)
        #expect((0..<6).allSatisfy { model.document?.page(at: $0)?.string?.contains("SECRET") == true })
    }

    @Test func cancelLeavesTheDocumentAndTheBoxes() async throws {
        let (model, url) = try await waiting(4)
        let before = try Data(contentsOf: url)
        let pages = (0..<4).map { model.document?.page(at: $0) }
        let isApplied = await model.applyRedactions { document, password, boxes, progress in
            try await Redaction.replacements(in: document, password: password, boxes: boxes) { done, total in
                progress(done, total)
                if done == 2 { model.cancelRedactions() }
            }
        }
        #expect(!isApplied && !model.redactionFailed && !model.isRedacting)
        #expect(model.pendingRedactionCount == 4 && !model.canUndo)
        #expect((0..<4).allSatisfy { model.document?.page(at: $0) === pages[$0] })
        #expect(try Data(contentsOf: url) == before)
        #expect(await model.applyRedactions(), "it can be tried again")
    }

    /// Cancel tapped when the last page has just been made still means nothing.
    @Test func cancelAfterTheLastPageLeavesTheDocumentToo() async throws {
        let (model, url) = try await waiting(2)
        let before = try Data(contentsOf: url)
        let isApplied = await model.applyRedactions { document, password, boxes, progress in
            let made = try await Redaction.replacements(in: document, password: password, boxes: boxes, progress: progress)
            model.cancelRedactions()
            return made
        }
        #expect(!isApplied && model.pendingRedactionCount == 2 && !model.canUndo)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func nothingElseChangesTheDocumentMeanwhile() async throws {
        let (model, url) = try await waiting(3)
        model.addWatermark(WatermarkStyle())
        let before = try Data(contentsOf: url), edits = model.edits
        var wasAsked = false
        let isApplied = await model.applyRedactions { document, password, boxes, progress in
            #expect(model.isRedacting)
            model.undo()
            model.redo()
            model.rotatePages([0], by: 90)
            model.deletePages([1])
            model.setInfo(.init(title: "Other", author: ""))
            model.crop(pages: [0], toDisplay: CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5))
            model.resetCrop(pages: [0])
            model.addPageNumbers(PageNumberStyle())
            model.addRedaction(CGRect(x: 0, y: 0, width: 50, height: 50), page: 0)
            model.removeRedaction(page: 0, at: 0)
            model.discardRedactions()
            model.closeToolMode()
            #expect(!model.protect(with: "pw") && !model.removePassword() && !model.revertToOriginal())
            let isRunningTwice = await model.applyRedactions()
            #expect(!isRunningTwice)
            #expect(model.askBeforeLeaving(), "the reader doesn't close")
            wasAsked = model.leaveRequest != nil
            #expect(model.edits == edits && model.pendingRedactionCount == 3 && model.toolMode == .redact)
            #expect((try? Data(contentsOf: url)) == before)
            return try await Redaction.replacements(in: document, password: password, boxes: boxes, progress: progress)
        }
        #expect(!wasAsked, "no question about boxes that are being applied")
        #expect(isApplied && model.document?.pageCount == 3 && model.document?.page(at: 0)?.rotation == 0)
        #expect(model.edits == edits + 1)
    }

    @Test func aProtectedDocumentIsRedactedInTheBackgroundToo() async throws {
        let (model, url) = try await waiting(3, password: "pw")
        #expect(await model.applyRedactions())
        let saved = try #require(PDFDocument(url: url))
        #expect(saved.isLocked && saved.unlock(withPassword: "pw"))
        #expect(saved.string?.contains("SECRET") != true)
    }

    // MARK: The picture is what was on the screen

    /// How the page looks, and how it looks redacted with one small box in an empty corner.
    private func compare(_ model: ReaderModel, page index: Int = 0) async throws -> Double {
        let page = try #require(model.document?.page(at: index))
        let before = try #require(PageImage.image(of: page, dpi: 300))
        model.addRedaction(CGRect(x: 590, y: 4, width: 4, height: 4), page: index)
        #expect(await model.applyRedactions())
        let redacted = try #require(model.document?.page(at: index))
        let after = try #require(PageImage.image(of: redacted, dpi: 300))
        return MarkupFixture.difference(before, after)
    }

    @Test(arguments: [0, 90])
    func marksMadeJustNowLookTheSame(rotation: Int) async throws {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["Marked words"], rotation: rotation), named: "Marks \(rotation).pdf", in: folder)
        let (model, view) = await MarkupFixture.open(url)
        let page = try #require(model.document?.page(at: 0))
        MarkupFixture.select("Marked", on: page, in: view, model: model)
        model.markup(.highlight, color: .yellow)
        MarkupFixture.select("words", on: page, in: view, model: model)
        model.markup(.underline, color: .systemRed)
        let shown = view.convert(page.bounds(for: .cropBox), from: page)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: shown.minX + shown.width * x, y: shown.minY + shown.height * y) }
        model.beginShape(.ellipse, color: .blue)
        model.commitShape(from: point(0.2, 0.3), to: point(0.5, 0.5))
        model.beginShape(.arrow, color: .red)
        model.commitShape(from: point(0.6, 0.3), to: point(0.8, 0.5))
        model.cancelMode()
        model.addComment(at: point(0.8, 0.7), text: "Note")
        MarkupFixture.place(MarkupFixture.signature, in: model, at: CGRect(origin: point(0.2, 0.6), size: CGSize(width: 90, height: 36)))
        model.beginPlacing(text: "Typed text", size: 20)
        model.placement?.rect = CGRect(origin: point(0.2, 0.8), size: CGSize(width: 100, height: 24))
        model.commitPlacement()
        model.addWatermark(WatermarkStyle())
        #expect(page.annotations.count >= 8)
        let difference = try await compare(model)
        #expect(difference < 0.002, "\(difference)")
    }

    @Test func aFilledFormLooksTheSame() async throws {
        let url = folder.appending(path: "Form.pdf")
        try FormFixture.write(to: url)
        let (model, _) = await MarkupFixture.open(url)
        let document = try #require(model.document)
        let widgets = FormFields.widgets(in: document)
        func fill(_ name: String, _ value: FieldValue) { widgets.filter { $0.fieldName == name }.prefix(1).forEach { FormFields.set($0, value: value) } }
        fill("name", .text("Ada Lovelace"))
        fill("notes", .text("First line\nSecond line"))
        fill("agree", .on(true))
        fill("drink", .on(true))
        fill("colour", .choice("Blue"))
        model.syncFields()
        let difference = try await compare(model)
        #expect(difference < 0.002, "\(difference)")
    }

    @Test func theSampleLooksTheSame() async throws {
        let url = try MarkupFixture.write(try WelcomeGuide.data(), named: "Sample.pdf", in: folder)
        for page in 0..<4 {
            let (model, _) = await MarkupFixture.open(url)
            let difference = try await compare(model, page: page)
            #expect(difference < 0.002, "page \(page + 1): \(difference)")
        }
    }
}
