import AppKit
import PDFKit
import Testing
@testable import PDFoundry

/// File › Print…, File › Share and View › Document Info (⌘I). No print job is run and no share sheet is opened:
/// the document hands what it would print or share to its test hooks instead.
@MainActor
@Suite(.serialized)
struct PrintShareInfoTests {
    private let folder: URL
    private static let pdfType = "com.adobe.pdf"

    init() throws {
        folder = try MarkupFixture.folder("PrintShareInfoTests")
    }

    // MARK: Helpers

    private func open(_ name: String = "Report.pdf", pages: [String] = ["First page words", "Second page"]) throws -> PDFoundryDocument {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(pages), named: name, in: folder)
        return try PDFoundryDocument(contentsOf: url, ofType: Self.pdfType)
    }

    private func window(for document: PDFoundryDocument) throws -> DocumentWindowController {
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        return controller
    }

    private func untitled(_ name: String = "Draft", password: String? = nil) throws -> PDFoundryDocument {
        let pdf = try #require(PDFDocument(data: MarkupFixture.textPDF(["Draft page"])))
        let data = try #require(pdf.dataRepresentation(options: PDFOperations.writeOptions(password: password)))
        if password != nil {
            let real = PDFoundryDocument.passwordAsker
            PDFoundryDocument.passwordAsker = ScriptedPasswords([])
            defer { PDFoundryDocument.passwordAsker = real }
            return try PDFoundryDocument(untitled: data, name: name, password: password)
        }
        return try PDFoundryDocument(untitled: data, name: name, password: nil)
    }

    private func menuItem(_ action: Selector) -> NSMenuItem {
        NSMenuItem(title: "", action: action, keyEquivalent: "")
    }

    private var mail: NSSharingService { NSSharingService(named: .composeEmail) ?? NSSharingService(title: "Test", image: NSImage(), alternateImage: nil) {} }

    // MARK: Document Info

    @Test func infoEditIsOneUndoStepAndMarksEdited() throws {
        let document = try open()
        let controller = try window(for: document)
        defer { document.close() }
        let model = try #require(document.model)
        #expect(controller.validateMenuItem(menuItem(#selector(DocumentWindowController.showDocumentInfo(_:)))))
        controller.showDocumentInfo(nil)
        #expect(controller.state.showInfo)
        #expect(!document.isDocumentEdited)

        controller.state.saveInfo(DocumentInfo.Editable(title: "Lease", author: "Fahed", subject: "Rent", keywords: "a, b"))
        #expect(document.isDocumentEdited)
        #expect(document.documentInfo?.title == "Lease")
        let saved = try #require(PDFDocument(data: try document.data(ofType: Self.pdfType)))
        #expect(saved.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Lease")
        #expect(saved.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == "Fahed")

        // One Undo takes back all four entries at once.
        #expect(controller.canUndoEdit)
        controller.undoEdit(nil)
        #expect(document.documentInfo?.editable == DocumentInfo.Editable())
        #expect(!controller.canUndoEdit, "the whole edit was one step")
        controller.redoEdit(nil)
        #expect(document.documentInfo?.author == "Fahed")
    }

    /// PDFKit drops the information of a PDF read without an information dictionary when it writes it; the saved
    /// bytes still carry the edit, and a protected document stays protected.
    @Test func infoIsSavedInAProtectedDocument() throws {
        let document = try untitled("Secret", password: "pw-3")
        let controller = try window(for: document)
        defer { document.close() }
        controller.state.saveInfo(DocumentInfo.Editable(title: "Lease", keywords: "rent, flat"))
        let saved = try #require(PDFDocument(data: try document.data(ofType: Self.pdfType)))
        #expect(saved.isLocked)
        #expect(saved.unlock(withPassword: "pw-3"))
        #expect(saved.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Lease")
        #expect(DocumentInfo.Editable(saved.documentAttributes ?? [:]).keywords == "rent, flat")
    }

    /// One line per annotation, as read back: its type, field, value, button state name, place and flags.
    private func summary(of pdf: PDFDocument) -> [String] {
        (0..<pdf.pageCount).flatMap { index in
            (pdf.page(at: index)?.annotations ?? []).map { a in
                let value = FormFields.value(of: a).map { "\($0)" } ?? "-"
                let flags = a.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/F")).map { "\($0)" } ?? "-"
                return "\(a.type ?? "?") \(a.fieldName ?? "") \(value) \(a.buttonWidgetStateString) "
                    + "\(Int(a.bounds.minX)),\(Int(a.bounds.minY)) F\(flags)"
            }
        }.sorted()
    }

    /// Fills the form (checkbox ticked, Coffee chosen), adds a signature stamp and a watermark, optionally changes
    /// Document Info, saves, and reads the saved file back.
    private func savedForm(_ name: String, info: Bool, yesNo: Bool = false) throws -> (summary: [String], raw: [String], title: String?) {
        let url = folder.appending(path: name)
        if yesNo { try Data(FormFixture.yesNoSource().utf8).write(to: url) } else { try FormFixture.write(to: url) }
        let document = try PDFoundryDocument(contentsOf: url, ofType: Self.pdfType)
        let controller = try window(for: document)
        defer { document.close() }
        let model = try #require(document.model)
        let pdf = try #require(model.document)
        let widgets = FormFields.widgets(in: pdf)
        // Checkbox ticked; the second radio button (Coffee, or No) chosen.
        let box = try #require(widgets.first { $0.fieldName == (yesNo ? "copies" : "agree") })
        #expect(FormFields.set(box, value: .on(true)))
        let second = try #require(widgets.first { $0.fieldName == (yesNo ? "answer" : "drink") && $0.bounds.minX > 100 })
        #expect(FormFields.set(second, value: .on(true)))
        model.syncFields()
        let page = try #require(pdf.page(at: 0))
        let image = try #require(MarkupFixture.signature.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let stamp = ImageStampAnnotation(image: image, bounds: CGRect(x: 320, y: 340, width: 200, height: 80))
        Annotations.tag(stamp)
        page.addAnnotation(stamp)
        model.addWatermark(WatermarkStyle())
        if info { controller.state.saveInfo(DocumentInfo.Editable(title: "Form", author: "Fahed")) }

        let saved = folder.appending(path: "Saved " + name)
        try document.data(ofType: Self.pdfType).write(to: saved)
        let reopened = try PDFoundryDocument(contentsOf: saved, ofType: Self.pdfType)
        defer { reopened.close() }
        let back = try #require(reopened.model?.document)
        // Also as PDFKit reads the file, before the reader repairs anything.
        let raw = try #require(PDFDocument(url: saved))
        return (summary(of: back), summary(of: raw), reopened.documentInfo?.title)
    }

    /// A form read without an information dictionary: changing its Document Info (a second write by PDFKit) keeps the
    /// ticked checkbox, the chosen radio button, a signature and a locked watermark exactly as a plain save does.
    @Test func infoOnAFormWithoutInfoKeepsEverythingElse() throws {
        #expect(!FormFixture.source().contains("/Info"), "the fixture has no information dictionary")
        let plain = try savedForm("Plain.pdf", info: false)
        let withInfo = try savedForm("WithInfo.pdf", info: true)
        #expect(withInfo.title == "Form")
        #expect(plain.title == nil || plain.title == "")
        #expect(withInfo.summary == plain.summary)
        #expect(withInfo.raw == plain.raw, "the file itself holds the same as after a single write")
        #expect(plain.summary.contains { $0.hasPrefix("Widget agree on(true)") })
        #expect(plain.summary.filter { $0.hasPrefix("Widget drink on(true)") }.count == 1, "one radio button on")
        #expect(plain.summary.contains { $0.hasPrefix("Widget drink on(true) Coffee") })
        #expect(plain.summary.contains { $0.hasPrefix("Stamp") })
        #expect(plain.summary.contains { $0.hasPrefix("Watermark") })
    }

    /// The same with a Yes/No radio group and a checkbox with two widgets named On (the names PDFKit loses).
    @Test func infoOnAYesNoFormWithoutInfoKeepsEverythingElse() throws {
        let plain = try savedForm("YesNo Plain.pdf", info: false, yesNo: true)
        let withInfo = try savedForm("YesNo WithInfo.pdf", info: true, yesNo: true)
        #expect(withInfo.title == "Form")
        #expect(withInfo.summary == plain.summary)
        #expect(withInfo.raw == plain.raw)
        #expect(plain.summary.filter { $0.hasPrefix("Widget answer on(true)") }.count == 1)
        #expect(plain.summary.filter { $0.hasPrefix("Widget copies on(true)") }.count == 2)
    }

    @Test func unchangedInfoIsNoEdit() throws {
        let document = try open()
        let controller = try window(for: document)
        defer { document.close() }
        controller.state.saveInfo(DocumentInfo.Editable())
        #expect(!document.isDocumentEdited)
        #expect(!controller.canUndoEdit)
    }

    @Test func infoSaysWhereTheFileIs() throws {
        let document = try open("Where.pdf")
        defer { document.close() }
        let info = try #require(document.documentInfo)
        #expect(info.fileName == "Where.pdf")
        #expect(info.location == PDFoundryDocument.folderPath(of: document.fileURL!))
        #expect(info.location.hasSuffix("PrintShareInfoTests") || info.location.contains("PrintShareInfoTests"))
        #expect(info.pageCount == 2)
        #expect(info.fileSize > 0)
    }

    @Test func folderPathStartsWithTheHomeFolderAsTilde() {
        let home = PDFoundryDocument.realHome
        let url = URL(filePath: home).appending(path: "Documents/Contracts/Lease.pdf")
        #expect(PDFoundryDocument.folderPath(of: url) == "~/Documents/Contracts")
        #expect(PDFoundryDocument.folderPath(of: URL(filePath: "/Volumes/Disk/Lease.pdf")) == "/Volumes/Disk")
    }

    @Test func untitledInfoSaysNotSaved() throws {
        let document = try untitled("Merged Document")
        defer { document.close() }
        let info = try #require(document.documentInfo)
        #expect(info.location == "Not saved")
        #expect(info.fileName == "Merged Document")
        #expect(info.fileSize == 0)
    }

    @Test func documentInfoIsAvailableReadOnlyToo() throws {
        let url = folder.appending(path: "Restricted.pdf")
        let pdf = try #require(PDFDocument(data: MarkupFixture.textPDF(["Locked"])))
        #expect(pdf.write(to: url, withOptions: [
            .ownerPasswordOption: "owner", .userPasswordOption: "", .accessPermissionsOption: NSNumber(value: 0),
        ]))
        let document = try PDFoundryDocument(contentsOf: url, ofType: Self.pdfType)
        let controller = try window(for: document)
        defer { document.close() }
        #expect(document.isReadOnlyPDF)
        #expect(controller.validateMenuItem(menuItem(#selector(DocumentWindowController.showDocumentInfo(_:)))))
        #expect(controller.toolbarItem(ReaderToolbar.info)?.isEnabled == true)
        controller.state.saveInfo(DocumentInfo.Editable(title: "Changed"))
        #expect(!document.isDocumentEdited, "a read-only document's information can't be changed")
        // Printing is not allowed by this file's owner.
        #expect(!document.validateUserInterfaceItem(menuItem(#selector(NSDocument.printDocument(_:)))))
    }

    // MARK: Print

    @Test func printUsesTheDocumentAsShown() throws {
        let document = try open()
        _ = try window(for: document)
        defer { document.close() }
        #expect(document.validateUserInterfaceItem(menuItem(#selector(NSDocument.printDocument(_:)))))
        let model = try #require(document.model)
        let page = try #require(model.document?.page(at: 0))
        let mark = PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 80, height: 20), forType: .square, withProperties: nil)
        page.addAnnotation(mark)

        let operation = try document.printOperation(withSettings: [:])
        #expect(operation.view != nil)
        #expect(operation.jobTitle == document.displayName)
    }

    @Test func printWaitsForTheRedactionQuestion() throws {
        for answer in [ReaderWindowState.LeaveAnswer.cancel, .discard] {
            let document = try open("Print \(answer).pdf")
            let controller = try window(for: document)
            defer { document.close() }
            var printed = 0
            document.printAfterQuestion = { _ in printed += 1 }
            let model = try #require(document.model)
            model.addRedaction(CGRect(x: 80, y: 650, width: 100, height: 30), page: 0)

            document.printDocument(nil)
            #expect(model.leaveRequest == .print)
            #expect(printed == 0)
            controller.state.answerLeave(answer)
            #expect(printed == (answer == .cancel ? 0 : 1))
        }
    }

    @Test func printWithoutBoxesGoesStraightOn() throws {
        let document = try open()
        _ = try window(for: document)
        defer { document.close() }
        var printed = 0
        document.printAfterQuestion = { _ in printed += 1 }
        document.printDocument(nil)
        #expect(printed == 1)
        #expect(document.model?.leaveRequest == nil)
    }

    // MARK: Share

    @Test func savedFileSharesTheFileItself() throws {
        let document = try open()
        _ = try window(for: document)
        defer { document.close() }
        var shared: [URL] = []
        document.shareAfterQuestion = { _, url in shared.append(url) }
        document.share(with: mail, completionHandler: nil)
        #expect(shared == [document.fileURL!])
    }

    @Test func shareWaitsForTheRedactionQuestion() throws {
        let document = try open()
        let controller = try window(for: document)
        defer { document.close() }
        var shared: [URL] = []
        var finished: [Bool] = []
        document.shareAfterQuestion = { _, url in shared.append(url) }
        let model = try #require(document.model)
        model.addRedaction(CGRect(x: 80, y: 650, width: 100, height: 30), page: 0)

        document.share(with: mail) { finished.append($0) }
        #expect(model.leaveRequest == .share)
        controller.state.answerLeave(.cancel)
        #expect(shared.isEmpty)
        #expect(finished == [false])

        document.share(with: mail, completionHandler: nil)
        controller.state.answerLeave(.discard)
        #expect(shared.count == 1)
    }

    @Test func untitledSharesATemporaryCopyNamedAfterTheWindow() throws {
        let document = try untitled("Scan Dec 17")
        _ = try window(for: document)
        // Closed again below to check the copy goes; closing twice does nothing more.
        defer { document.close() }
        var shared: [URL] = []
        document.shareAfterQuestion = { _, url in shared.append(url) }
        document.share(with: mail, completionHandler: nil)
        let copy = try #require(shared.first)
        #expect(copy.lastPathComponent == "Scan Dec 17.pdf")
        #expect(copy.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(PDFDocument(url: copy)?.page(at: 0)?.string?.contains("Draft page") == true)
        #expect(document.fileURL == nil, "no file is made for the document itself")

        // A second share replaces the first copy; closing removes the last.
        document.share(with: mail, completionHandler: nil)
        let second = try #require(shared.last)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
        document.close()
        #expect(!FileManager.default.fileExists(atPath: second.path))
    }

    @Test func sharedCopyOfAProtectedDocumentKeepsItsPassword() throws {
        let document = try untitled("Secret", password: "pw-9")
        _ = try window(for: document)
        defer { document.close() }
        #expect(document.model?.isProtected == true)
        var shared: [URL] = []
        document.shareAfterQuestion = { _, url in shared.append(url) }
        document.share(with: mail, completionHandler: nil)
        let url = try #require(shared.first)
        let copy = try #require(PDFDocument(url: url))
        #expect(copy.isLocked)
        #expect(copy.unlock(withPassword: "pw-9"))
    }

    @Test func shareNamesAreSafeFileNames() {
        #expect(PDFoundryDocument.shareFileName(for: "A/B: C") == "A-B- C.pdf")
        #expect(PDFoundryDocument.shareFileName(for: "  ") == "Untitled.pdf")
        #expect(PDFoundryDocument.shareFileName(for: ".hidden") == "hidden.pdf")
    }

    /// The share of a document with no file keeps every other delegate call (the window to share from…) going to the
    /// service's earlier delegate.
    @Test func shareWatcherPassesOtherCallsOn() {
        final class Earlier: NSObject, NSSharingServiceDelegate {
            let window = NSWindow()
            func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
                                sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
                window
            }
        }
        let earlier = Earlier()
        var finished: [Bool] = []
        let watcher = ShareWatcher(previous: earlier) { finished.append($0) }
        let selector = #selector(NSSharingServiceDelegate.sharingService(_:sourceWindowForShareItems:sharingContentScope:))
        #expect(watcher.responds(to: selector))
        #expect(watcher.forwardingTarget(for: selector) as AnyObject? === earlier)
        #expect(!watcher.responds(to: #selector(NSSharingServiceDelegate.sharingService(_:sourceFrameOnScreenForShareItem:))))
        watcher.sharingService(mail, didShareItems: [])
        watcher.sharingService(mail, didShareItems: [])
        #expect(finished == [true], "reports once")
    }

    @Test func toolbarHasShare() throws {
        let document = try open()
        let controller = try window(for: document)
        defer { document.close() }
        let item = try #require(controller.toolbarItem(ReaderToolbar.share) as? NSSharingServicePickerToolbarItem)
        let delegate = try #require(item.delegate)
        let items = delegate.items(for: item)
        #expect(items.count == 1 && items.first as? PDFoundryDocument === document, "the document shares itself")
    }
}
