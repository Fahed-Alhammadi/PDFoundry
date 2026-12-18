import AppKit
import CryptoKit
import PDFKit
import Testing
@testable import PDFoundry

/// The Mac's Tools: where each tool's result goes (in place, a new untitled window, or new files in a folder that
/// never replace a file), the source never written, and the entry points from the menu and the start window.
@MainActor
@Suite(.serialized)
struct ToolsTests {
    private let folder: URL
    private static let pdfType = "com.adobe.pdf"

    init() throws {
        folder = try MarkupFixture.folder("ToolsTests")
    }

    // MARK: Helpers

    private func file(_ pages: [String] = ["Alpha", "Bravo", "Charlie"], named name: String = "A.pdf") throws -> URL {
        try MarkupFixture.write(MarkupFixture.textPDF(pages), named: name, in: folder)
    }

    private func open(_ url: URL) throws -> PDFoundryDocument {
        try PDFoundryDocument(contentsOf: url, ofType: Self.pdfType)
    }

    private func digest(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    private func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }

    private func protectedData(_ pages: [String], password: String) throws -> Data {
        let document = try #require(PDFDocument(data: MarkupFixture.textPDF(pages)))
        return try #require(document.dataRepresentation(options: PDFOperations.writeOptions(password: password)))
    }

    /// A picture of `text`, as a scanner makes: no text layer.
    private static func picture(of text: String) -> PlatformImage {
        let format = TestImageRendererFormat()
        format.scale = 1
        return TestImageRenderer(size: CGSize(width: 612, height: 792), format: format).image { context in
            PlatformColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 612, height: 792))
            (text as NSString).draw(in: CGRect(x: 40, y: 300, width: 532, height: 120),
                                    withAttributes: [.font: PlatformFont.systemFont(ofSize: 56, weight: .semibold),
                                                     .foregroundColor: PlatformColor.black])
        }
    }

    /// A scan: `count` pages, each only a picture of words.
    private func scan(pages count: Int, named name: String = "Scan.pdf") throws -> URL {
        let data = TestPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
            for index in 0..<count {
                context.beginPage()
                Self.picture(of: "Page \(index + 1) total").platformDraw(in: CGRect(x: 0, y: 0, width: 612, height: 792))
            }
        }
        return try MarkupFixture.write(data, named: name, in: folder)
    }

    /// A page with a large, noisy picture (it compresses badly losslessly) and a line of text.
    private func photoPDF(named name: String = "Photo.pdf") throws -> URL {
        let side = 1600
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        var seed: UInt32 = 12345
        for index in stride(from: 0, to: bytes.count, by: 4) {
            seed = seed &* 1_103_515_245 &+ 12345
            let base = UInt8((index / 4 / side) * 200 / side)
            bytes[index] = base &+ UInt8(seed >> 24 & 0x1F)
            bytes[index + 1] = UInt8(seed >> 16 & 0xFF) / 2 &+ 60
            bytes[index + 2] = 140 &+ UInt8(seed >> 8 & 0x3F)
            bytes[index + 3] = 255
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let photo = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        let data = TestPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
            context.beginPage()
            PlatformImage(cgImage: photo, scale: 1).platformDraw(in: CGRect(x: 56, y: 150, width: 500, height: 500))
            ("Holiday photos" as NSString).draw(at: CGPoint(x: 56, y: 80), withAttributes: [.font: PlatformFont.systemFont(ofSize: 24)])
        }
        return try MarkupFixture.write(data, named: name, in: folder)
    }

    /// Puts in recording seams for the length of `body`, and restores the real ones.
    private func withSeams(panels: FakePanels = FakePanels(), opened: PDFoundryDocument? = nil,
                           _ body: (Recorder) async throws -> Void) async rethrows {
        let recorder = Recorder()
        let (realPanels, realPresent, realReport, realOpen) = (MacTools.panels, MacTools.present, MacTools.report, MacTools.openDocument)
        MacTools.panels = panels
        MacTools.present = { sheet, document in recorder.sheets.append((sheet, document)) }
        MacTools.report = { message, _ in recorder.messages.append(message) }
        MacTools.openDocument = { url in
            recorder.openedURLs.append(url)
            return opened
        }
        defer {
            MacTools.panels = realPanels
            MacTools.present = realPresent
            MacTools.report = realReport
            MacTools.openDocument = realOpen
        }
        try await body(recorder)
    }

    // MARK: Folder output never replaces a file

    @Test func splitPartsNeverOverwrite() throws {
        let existing = try MarkupFixture.write(Data("keep me".utf8), named: "A (part 1).pdf", in: folder)
        let before = try digest(existing)
        let input = ToolInput(name: "A", data: MarkupFixture.textPDF(["1", "2", "3"]), password: nil, pageCount: 3)
        let parts = try MacTools.splitParts(input, into: [[0], [1, 2]])
        let written = try MacTools.writeParts(parts, baseName: "A", into: folder)
        #expect(names(written) == ["A (part 1) 2.pdf", "A (part 2).pdf"])
        #expect(try digest(existing) == before, "the file already there is untouched")
        #expect(PDFDocument(url: written[0])?.pageCount == 1)
        #expect(PDFDocument(url: written[1])?.pageCount == 2)

        // Again: the next free names.
        let again = try MacTools.writeParts(parts, baseName: "A", into: folder)
        #expect(names(again) == ["A (part 1) 3.pdf", "A (part 2) 2.pdf"])
    }

    @Test func splitPartsOfAProtectedFileKeepThePassword() throws {
        let input = ToolInput(name: "Locked", data: try protectedData(["1", "2"], password: "pw-1"), password: "pw-1", pageCount: 2)
        let written = try MacTools.writeParts(try MacTools.splitParts(input, into: [[0], [1]]), baseName: "Locked", into: folder)
        #expect(names(written) == ["Locked (part 1).pdf", "Locked (part 2).pdf"])
        for url in written {
            let part = try #require(PDFDocument(url: url))
            #expect(part.isLocked)
            #expect(part.unlock(withPassword: "pw-1"))
        }
    }

    @Test func exportImagesNeverOverwrite() async throws {
        let existing = try MarkupFixture.write(Data("keep me".utf8), named: "A page 1.png", in: folder)
        let before = try digest(existing)
        let input = ToolInput(name: "A", data: MarkupFixture.textPDF(["One", "Two"]), password: nil, pageCount: 2)
        let written = try await MacTools.exportImages(input, pages: [0, 1], png: true, dpi: 72, into: folder)
        #expect(names(written) == ["A page 1 2.png", "A page 2.png"])
        #expect(try digest(existing) == before, "the file already there is untouched")
        for url in written {
            #expect(NSImage(contentsOf: url) != nil, "a picture")
        }
        let jpegs = try await MacTools.exportImages(input, pages: [1], png: false, dpi: 72, into: folder)
        #expect(names(jpegs) == ["A page 2.jpg"])
        // Nothing is left in the temporary folder the pictures were made in.
        #expect(written.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL })
    }

    /// Waits (a few turns of the main actor) until the held folder panel is up.
    private func waitForPanel(_ panels: FakePanels) async {
        for _ in 0..<200 where !panels.isShowingFolderPanel { await Task.yield() }
    }

    private func contents(_ url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }

    @Test func cancellingSplitWhileTheFolderPanelIsUpWritesNothing() async throws {
        let output = folder.appending(path: "Parts")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let panels = FakePanels(folder: output)
        panels.holdsFolder = true
        let input = ToolInput(name: "A", data: MarkupFixture.textPDF(["1", "2"]), password: nil, pageCount: 2)
        try await withSeams(panels: panels) { _ in
            let task = Task { try await MacTools.split(input, into: [[0], [1]], on: nil) }
            await waitForPanel(panels)
            #expect(panels.asked == ["Split PDF"])
            task.cancel()
            panels.answerFolder()
            let result = await task.result
            #expect(throws: CancellationError.self) { try result.get() }
        }
        #expect(try contents(output).isEmpty, "nothing written after Cancel")

        // Not cancelled: written.
        let done = FakePanels(folder: output)
        try await withSeams(panels: done) { _ in
            let written = try #require(try await MacTools.split(input, into: [[0], [1]], on: nil))
            #expect(names(written) == ["A (part 1).pdf", "A (part 2).pdf"])
        }
        // Cancel in the panel: nothing.
        try await withSeams(panels: FakePanels(folder: nil)) { _ in
            let written = try await MacTools.split(input, into: [[0]], on: nil)
            #expect(written == nil)
        }
    }

    @Test(arguments: [false, true])
    func cancellingExportWritesNothing(afterTheFolderIsChosen: Bool) async throws {
        let output = folder.appending(path: "Pictures \(afterTheFolderIsChosen)")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: output.appending(path: "Other.txt"))
        let panels = FakePanels(folder: output)
        panels.holdsFolder = true
        let input = ToolInput(name: "A", data: MarkupFixture.textPDF((1...8).map { "Page \($0)" }), password: nil, pageCount: 8)
        try await withSeams(panels: panels) { _ in
            let task = Task { try await MacTools.exportImages(input, pages: Array(0..<8), png: true, dpi: 300, on: nil) }
            await waitForPanel(panels)
            if afterTheFolderIsChosen {
                // The folder is chosen and the pictures are being made when Cancel comes.
                panels.answerFolder()
                await Task.yield()
                task.cancel()
            } else {
                task.cancel()
                panels.answerFolder()
            }
            let result = await task.result
            #expect(throws: CancellationError.self) { try result.get() }
        }
        #expect(try contents(output) == ["Other.txt"], "the folder is as it was")
    }

    // MARK: New untitled documents, the source never written

    @Test func compressOpensUntitledAndLeavesSourceAlone() async throws {
        let url = try photoPDF()
        let before = try digest(url)
        let source = try open(url)
        defer { source.close() }
        let input = try #require(ToolInput(document: source))
        let compressed = try #require(try await MacTools.compress(input, level: .smaller, display: false))
        defer { compressed.close() }
        #expect(compressed.fileURL == nil, "untitled: nothing is written until the user saves")
        #expect(compressed.isDocumentEdited, "closing it asks to save")
        #expect(compressed.displayName == "Photo (compressed)")
        #expect(NSDocumentController.shared.documents.contains { $0 === compressed })
        let data = try #require(compressed.model?.documentData())
        #expect(data.count < input.data.count)
        #expect(try digest(url) == before, "the source file is never written")
        #expect(!source.isDocumentEdited)
    }

    @Test func compressOfAProtectedDocumentKeepsItsPassword() async throws {
        let url = try photoPDF(named: "Plain.pdf")
        let pdf = try #require(PDFDocument(url: url))
        let lockedData = try #require(pdf.dataRepresentation(options: PDFOperations.writeOptions(password: "pw-2")))
        let locked = try MarkupFixture.write(lockedData, named: "Locked.pdf", in: folder)
        let input = try #require(try ToolInput.load(locked, asker: ScriptedPasswords(["nope", "pw-2"])))
        #expect(input.password == "pw-2")
        let real = PDFoundryDocument.passwordAsker
        PDFoundryDocument.passwordAsker = ScriptedPasswords([])
        defer { PDFoundryDocument.passwordAsker = real }
        let compressed = try #require(try await MacTools.compress(input, level: .smallest, display: false))
        defer { compressed.close() }
        #expect(compressed.model?.isProtected == true, "opened with the password, without asking")
        let savedData = try #require(compressed.model?.documentData())
        let saved = try #require(PDFDocument(data: savedData))
        #expect(saved.isLocked)
        #expect(saved.unlock(withPassword: "pw-2"))
    }

    @Test func extractOpensUntitledWithThePages() throws {
        let url = try file(["Alpha", "Bravo", "Charlie"], named: "Report.pdf")
        let before = try digest(url)
        let input = try #require(try ToolInput.load(url, asker: ScriptedPasswords([])))
        let extracted = try MacTools.extract([2, 0], from: input, display: false)
        defer { extracted.close() }
        #expect(extracted.displayName == "Report (pages)")
        #expect(extracted.fileURL == nil && extracted.isDocumentEdited)
        let pages = try #require(extracted.model?.document)
        #expect(pages.pageCount == 2)
        #expect(pages.page(at: 0)?.string?.contains("Alpha") == true, "in document order")
        #expect(pages.page(at: 1)?.string?.contains("Charlie") == true)
        #expect(try digest(url) == before)
    }

    @Test func mergeJoinsInOrderAndRefusesProtectedFiles() throws {
        let a = try file(["A1", "A2"], named: "A.pdf")
        let b = try file(["B1"], named: "B.pdf")
        let locked = try MarkupFixture.write(try protectedData(["L"], password: "pw"), named: "Locked.pdf", in: folder)
        let loaded = MacTools.loadMergeInputs([b, a])
        #expect(loaded.problems.isEmpty)
        let merged = try MacTools.merge(loaded.inputs, display: false)
        defer { merged.close() }
        #expect(merged.displayName == "Merged Document")
        let document = try #require(merged.model?.document)
        #expect(document.pageCount == 3)
        #expect(document.page(at: 0)?.string?.contains("B1") == true)
        #expect(document.page(at: 2)?.string?.contains("A2") == true)
        #expect(throws: PDFoundryError.protectedSource("Locked")) {
            try MacTools.merge(MacTools.loadMergeInputs([a, locked]).inputs, display: false)
        }
    }

    /// Names of new documents carry the date and time without ":" (the Finder shows it as "/"), as "10.05".
    @Test func untitledNamesHaveNoColon() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 10, minute: 5)))
        let name = MacDocuments.untitledName("Scan", at: date)
        #expect(name.hasPrefix("Scan "))
        #expect(name.hasSuffix(" 10.05"))
        #expect(!name.contains(":") && !name.contains("/"))
        #expect(name.contains("2026"))
    }

    @Test func createFromImagesMakesOnePagePerPicture() throws {
        var urls: [URL] = []
        for index in 0..<2 {
            let image = Self.picture(of: "Photo \(index)")
            let tiff = try #require(image.tiffRepresentation)
            let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            urls.append(try MarkupFixture.write(png, named: "photo-\(index).png", in: folder))
        }
        let created = try MacTools.createFromImages(urls, display: false)
        defer { created.close() }
        #expect(created.model?.document?.pageCount == 2)
        #expect(created.displayName?.hasPrefix("Images ") == true)
        #expect(created.displayName?.contains(":") == false, "a name the Finder shows as it is")
        #expect(created.fileURL == nil && created.isDocumentEdited)
    }

    // MARK: Review Focus 5: closing the window while a long tool runs

    @Test(.enabled(if: VisionText.works, VisionText.unavailable))
    func closingWindowDuringOCRDoesNotWrite() async throws {
        let url = try scan(pages: 10)
        let before = try digest(url)
        let document = try open(url)
        let model = try #require(document.model)
        #expect(model.pagesNeedingText.count == 10)
        var reported: [Int] = []
        let running = try #require(MacTools.makeSearchable(in: document) { done, _ in
            reported.append(done)
            // Closed after the first page has been read.
            if done == 1 { document.close() }
        })
        #expect(document.hasRunningTools)
        let result = await running.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(reported == [1], "the reading stopped at the next page")
        #expect(!document.hasRunningTools)
        #expect(document.isClosed)
        #expect(!document.isDocumentEdited, "nothing was put into the closed document")
        #expect(model.pagesNeedingText.count == 10, "the pages are as they were")
        #expect(!model.canUndo)
        #expect(try digest(url) == before, "the file is unchanged")
        #expect(MacTools.makeSearchable(in: document) { _, _ in } == nil, "nothing starts on a closed document")
    }

    @Test func closingTheSourceCancelsCompress() async throws {
        let url = try photoPDF(named: "Big.pdf")
        let source = try open(url)
        let input = try #require(ToolInput(document: source))
        let before = NSDocumentController.shared.documents.count
        let running = try #require(source.runTool { try await MacTools.compress(input, level: .smaller, display: false) })
        source.close()
        let result = await running.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(NSDocumentController.shared.documents.count == before, "no window opened for a closed source")
    }

    // MARK: Entry points

    @Test func availabilityFollowsTheDocument() throws {
        for tool in PDFTool.allCases {
            #expect(MacTools.isAvailable(tool) == (tool != .scan), "no document: \(tool) asks for files")
        }
        let plain = try open(try file())
        defer { plain.close() }
        for tool in PDFTool.allCases where tool != .scan {
            #expect(MacTools.isAvailable(tool, in: plain), "\(tool)")
        }
        let lockedURL = try MarkupFixture.write(try protectedData(["x"], password: "pw"), named: "Locked.pdf", in: folder)
        let real = PDFoundryDocument.passwordAsker
        PDFoundryDocument.passwordAsker = ScriptedPasswords(["pw"])
        defer { PDFoundryDocument.passwordAsker = real }
        let locked = try open(lockedURL)
        defer { locked.close() }
        #expect(!MacTools.isAvailable(.protect, in: locked), "already protected")
        #expect(MacTools.isAvailable(.watermark, in: locked))
    }

    @Test func newFileToolsUseTheOpenDocumentsContents() async throws {
        let document = try open(try file(["One", "Two"], named: "Contract.pdf"))
        defer { document.close() }
        let model = try #require(document.model)
        #expect(model.rotatePages([0], by: 90), "an unsaved edit")
        let panels = FakePanels()
        try await withSeams(panels: panels) { recorder in
            for tool in [PDFTool.extract, .split, .compress, .exportImages] {
                await MacTools.perform(tool, from: document)
            }
            #expect(panels.asked.isEmpty, "no file is asked for")
            #expect(recorder.sheets.map(\.0.kind) == ["extract", "split", "compress", "exportImages"])
            #expect(recorder.sheets.allSatisfy { $0.1 === document }, "on the document's window")
            guard case .split(let input) = recorder.sheets[1].0 else { Issue.record("not split"); return }
            #expect(input.name == "Contract")
            #expect(input.pageCount == 2)
            #expect(PDFDocument(data: input.data)?.page(at: 0)?.rotation == 90, "with the edit")
            #expect(input.owner === document)
        }
    }

    // MARK: Waiting redaction boxes

    /// Boxes the word "Secret" on the first page of `document`.
    private func boxSecret(in model: ReaderModel) throws {
        let page = try #require(model.document?.page(at: 0))
        let text = page.string ?? ""
        let range = try #require(text.range(of: "Secret"))
        let bounds = try #require(page.selection(for: NSRange(range, in: text))).bounds(for: page)
        model.addRedaction(bounds.insetBy(dx: -2, dy: -2), page: 0)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<150 where !condition() {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The data a recorded tool sheet works on.
    private func inputData(_ sheet: ToolSheet) -> Data? {
        switch sheet {
        case .merge(let inputs): inputs.first?.data
        case .extract(let input), .split(let input), .compress(let input), .exportImages(let input): input.data
        default: nil
        }
    }

    /// Like Print and Share: a tool that copies the open document asks Apply / Discard / Cancel about waiting boxes
    /// first, goes on only after Apply (fully done) or Discard, and never copies text a box covers after Apply.
    @Test(arguments: [ReaderWindowState.LeaveAnswer.apply, .discard, .cancel])
    func toolsThatCopyTheDocumentAskAboutWaitingBoxes(_ answer: ReaderWindowState.LeaveAnswer) async throws {
        for tool in [PDFTool.merge, .extract, .split, .compress, .exportImages] {
            let url = try file(["Secret plan here", "Second"], named: "Boxes \(tool) \(answer).pdf")
            let document = try open(url)
            let controller = DocumentWindowController(document: document)
            document.addWindowController(controller)
            defer {
                try? NSFileVersion.removeOtherVersionsOfItem(at: url)
                controller.close()
                document.close()
            }
            document.versionWarning = ScriptedVersionWarning(true)
            let model = try #require(document.model)
            try boxSecret(in: model)

            try await withSeams { recorder in
                let running = Task { await MacTools.perform(tool, from: document) }
                await waitUntil { model.leaveRequest != nil }
                #expect(model.leaveRequest == .tool, "\(tool): the window asks first")
                #expect(recorder.sheets.isEmpty, "\(tool): nothing is copied before the answer")
                controller.state.answerLeave(answer)
                await running.value
                switch answer {
                case .cancel:
                    #expect(recorder.sheets.isEmpty, "\(tool): Cancel stops the tool")
                    #expect(model.pendingRedactionCount == 1, "\(tool): the boxes stay")
                case .apply:
                    #expect(recorder.sheets.count == 1, "\(tool)")
                    let data = try #require(recorder.sheets.first.flatMap { inputData($0.0) })
                    let text = PDFDocument(data: data)?.string ?? ""
                    #expect(!text.contains("Secret"), "\(tool): the copy has no text a box covered")
                    #expect(model.pendingRedactionCount == 0)
                case .discard:
                    #expect(recorder.sheets.count == 1, "\(tool)")
                    #expect(model.pendingRedactionCount == 0)
                }
            }
        }
    }

    /// Apply that doesn't fully work (Cancel in the Versions warning) stops the tool, like Cancel.
    @Test func toolStopsWhenApplyIsCancelledInTheVersionsWarning() async throws {
        let url = try file(["Secret plan here"], named: "Boxes warning.pdf")
        let document = try open(url)
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        defer { controller.close(); document.close() }
        document.versionWarning = ScriptedVersionWarning(false)
        let model = try #require(document.model)
        try boxSecret(in: model)
        try await withSeams { recorder in
            let running = Task { await MacTools.perform(.extract, from: document) }
            await waitUntil { model.leaveRequest != nil }
            controller.state.answerLeave(.apply)
            await running.value
            #expect(recorder.sheets.isEmpty)
            #expect(model.pendingRedactionCount == 1)
        }
    }

    /// Closing the document while the question waits ends the tool (it never waits forever).
    @Test func closingWhileToolAsksEndsTheTool() async throws {
        let document = try open(try file(["Secret plan here"], named: "Boxes close.pdf"))
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        defer { controller.close() }
        let model = try #require(document.model)
        try boxSecret(in: model)
        try await withSeams { recorder in
            let running = Task { await MacTools.perform(.split, from: document) }
            await waitUntil { model.leaveRequest != nil }
            document.close()
            await running.value
            #expect(recorder.sheets.isEmpty)
        }
    }

    @Test func fromTheStartWindowToolsAskForAFile() async throws {
        let url = try file(["One"], named: "Picked.pdf")
        let panels = FakePanels(pdfs: [url])
        try await withSeams(panels: panels) { recorder in
            await MacTools.perform(.split, from: nil)
            #expect(panels.asked == ["Split PDF"])
            guard case .split(let input)? = recorder.sheets.first?.0 else { Issue.record("no split sheet"); return }
            #expect(input.name == "Picked")
            #expect(input.owner == nil)
            #expect(recorder.sheets.first?.1 == nil, "on the start window")

            // Cancel in the panel: nothing.
            panels.pdfs = []
            await MacTools.perform(.compress, from: nil)
            #expect(recorder.sheets.count == 1)
        }
    }

    @Test func protectedFileFromTheStartWindowAsksForItsPassword() async throws {
        let url = try MarkupFixture.write(try protectedData(["x", "y"], password: "pw-3"), named: "Secret.pdf", in: folder)
        let real = PDFoundryDocument.passwordAsker
        let answers = ScriptedPasswords(["wrong", "pw-3"])
        PDFoundryDocument.passwordAsker = answers
        defer { PDFoundryDocument.passwordAsker = real }
        try await withSeams(panels: FakePanels(pdfs: [url])) { recorder in
            await MacTools.perform(.extract, from: nil)
            #expect(answers.asked.map(\.wrong) == [false, true])
            guard case .extract(let input)? = recorder.sheets.first?.0 else { Issue.record("no extract sheet"); return }
            #expect(input.password == "pw-3")
            #expect(input.pageCount == 2)
        }
        // Cancel: no sheet.
        PDFoundryDocument.passwordAsker = ScriptedPasswords([nil])
        try await withSeams(panels: FakePanels(pdfs: [url])) { recorder in
            await MacTools.perform(.extract, from: nil)
            #expect(recorder.sheets.isEmpty)
            #expect(recorder.messages.isEmpty, "Cancel is not an error")
        }
    }

    @Test func inPlaceToolsRunOnTheOpenDocument() async throws {
        let document = try open(try file(["Words to hide"]))
        defer { document.close() }
        let model = try #require(document.model)
        let panels = FakePanels()
        try await withSeams(panels: panels) { recorder in
            await MacTools.perform(.redact, from: document)
            #expect(model.toolMode == .redact)
            model.closeToolMode()
            await MacTools.perform(.pageNumbers, from: document)
            await MacTools.perform(.watermark, from: document)
            await MacTools.perform(.makeSearchable, from: document)
            #expect(recorder.sheets.map(\.0.kind) == ["pageNumbers", "watermark", "makeSearchable"])
            #expect(recorder.sheets.allSatisfy { $0.1 === document })
            #expect(panels.asked.isEmpty)
            #expect(recorder.openedURLs.isEmpty, "no other file is opened")
        }
        #expect(!document.isDocumentEdited, "a sheet changes nothing until Add")
    }

    @Test func inPlaceToolsFromTheStartWindowOpenTheFileFirst() async throws {
        let url = try file(["Page"], named: "Chosen.pdf")
        let document = try open(url)
        defer { document.close() }
        try await withSeams(panels: FakePanels(pdfs: [url]), opened: document) { recorder in
            await MacTools.perform(.watermark, from: nil)
            #expect(recorder.openedURLs == [url], "the chosen file is opened in a document window")
            #expect(recorder.sheets.map(\.0.kind) == ["watermark"])
            #expect(recorder.sheets.first?.1 === document, "and the tool runs there")
        }
    }

    @Test func inPlaceToolsExplainWhatCantBeDone() async throws {
        let lockedURL = try MarkupFixture.write(try protectedData(["x"], password: "pw"), named: "Locked.pdf", in: folder)
        let real = PDFoundryDocument.passwordAsker
        PDFoundryDocument.passwordAsker = ScriptedPasswords(["pw"])
        defer { PDFoundryDocument.passwordAsker = real }
        let locked = try open(lockedURL)
        defer { locked.close() }
        let plainURL = try file(["y"], named: "Plain.pdf")
        let plain = try open(plainURL)
        defer { plain.close() }
        try await withSeams(panels: FakePanels(pdfs: [lockedURL]), opened: locked) { recorder in
            await MacTools.perform(.protect, from: nil)
            #expect(recorder.messages.count == 1)
            #expect(recorder.messages.first?.contains("already has a password") == true)
        }
        try await withSeams(panels: FakePanels(pdfs: [plainURL]), opened: plain) { recorder in
            await MacTools.runInPlace(.removePassword, on: nil)
            #expect(recorder.messages == ["“Plain” has no password."])
        }
    }

    @Test func pageNumbersAndWatermarkAreOneUndoStepEach() throws {
        let document = try open(try file(["One", "Two"]))
        defer { document.close() }
        let model = try #require(document.model)
        model.addPageNumbers(PageNumberStyle())
        #expect(document.isDocumentEdited)
        model.addWatermark(WatermarkStyle())
        #expect(model.document?.page(at: 0)?.annotations.count == 2)
        model.undo()
        model.undo()
        #expect(model.document?.page(at: 0)?.annotations.isEmpty == true)
    }

    // MARK: The Protect sheet's window (carried from Task 8)

    @Test func windowReaderReportsTheWindowAtOnce() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = WindowReportingView()
        var reported: [NSWindow?] = []
        view.onWindow = { reported.append($0) }
        window.contentView?.addSubview(view)
        #expect(reported.count == 1 && reported[0] === window, "reported as the view moves in, not on a later turn")
        view.removeFromSuperview()
        #expect(reported.count == 2 && reported[1] == nil)
    }

    @Test func protectWarningWithoutAWindowGoesOnTheAttachedSheet() async throws {
        let url = try file(["Secret"], named: "Sheet.pdf")
        let document = try open(url)
        defer { document.close() }
        document.makeWindowControllers()
        let window = try #require(document.windowForSheet)
        #expect(PDFoundryDocument.warningParent(of: window) === window, "no sheet: the window")
        // A sheet attaches only to a window on screen: this one is put far outside the visible screens.
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                             backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        window.beginSheet(sheet) { _ in }
        defer { window.endSheet(sheet) }
        try #require(window.attachedSheet === sheet)
        #expect(PDFoundryDocument.warningParent(of: window) === sheet, "on top of the sheet that asked, never behind it")

        let warning = ScriptedVersionWarning(false)
        document.versionWarning = warning
        #expect(await document.protectRemovingVersions(password: "pw", warningOn: nil) == .cancelled)
        #expect(warning.windows.count == 1 && warning.windows[0] === sheet)
        #expect(await document.protectRemovingVersions(password: "pw", warningOn: window) == .cancelled)
        #expect(warning.windows.last! === window, "a window passed by the caller is used as it is")
    }
}

/// Records what the tools showed and said.
@MainActor
final class Recorder {
    var sheets: [(ToolSheet, PDFoundryDocument?)] = []
    var messages: [String] = []
    var openedURLs: [URL] = []
}

/// Open panels that answer with set files, and remember which tools asked.
@MainActor
final class FakePanels: ToolPanels {
    var pdfs: [URL]
    var images: [URL]
    var folder: URL?
    private(set) var asked: [String] = []

    init(pdfs: [URL] = [], images: [URL] = [], folder: URL? = nil) {
        self.pdfs = pdfs
        self.images = images
        self.folder = folder
    }

    func choosePDFs(title: String, multiple: Bool) async -> [URL] {
        asked.append(title)
        return multiple ? pdfs : Array(pdfs.prefix(1))
    }

    func chooseImages() async -> [URL] {
        asked.append("images")
        return images
    }

    /// When set, the folder panel stays up until `answerFolder()`.
    var holdsFolder = false
    private var waiting: CheckedContinuation<Void, Never>?

    func chooseFolder(title: String, message: String, on window: NSWindow?) async -> URL? {
        asked.append(title)
        if holdsFolder { await withCheckedContinuation { waiting = $0 } }
        return folder
    }

    /// The user picks the folder in a held panel.
    func answerFolder() {
        waiting?.resume()
        waiting = nil
    }

    var isShowingFolderPanel: Bool { waiting != nil }
}
