import AppKit
import PDFKit
import Testing
@testable import PDFoundry

/// The menu bar: every menu and shortcut of the spec, the Edit menu's Undo and Redo (the document's model, or the
/// text being typed in), the commands the window answers, the Tools entry point, Help links, Continuity Camera
/// import, and the redaction question on Quit.
@MainActor
@Suite(.serialized)
struct MenuTests {
    private let folder: URL
    private static let pdfType = "com.adobe.pdf"

    init() throws {
        folder = try MarkupFixture.folder("MenuTests")
    }

    // MARK: Helpers

    private func open(_ name: String = "Menu.pdf", pages: [String] = ["First page", "Second page"]) throws -> PDFoundryDocument {
        let url = try MarkupFixture.write(MarkupFixture.textPDF(pages), named: name, in: folder)
        return try PDFoundryDocument(contentsOf: url, ofType: Self.pdfType)
    }

    /// A document with its window controller (the window is never shown).
    private func window(for document: PDFoundryDocument) throws -> (DocumentWindowController, DocumentWindow) {
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        let window = try #require(controller.window as? DocumentWindow)
        return (controller, window)
    }

    /// Every item of `menu` and its submenus, depth first.
    private func items(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map(items) ?? []) }
    }

    private func item(_ action: Selector, in menu: NSMenu) -> NSMenuItem? {
        items(menu).first { $0.action == action }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<150 where !condition() {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: Structure and shortcuts

    @Test func menusInOrder() {
        let menu = MainMenu.build()
        #expect(menu.items.map(\.title) == ["PDFoundry", "File", "Edit", "View", "Tools", "Window", "Help"])
        #expect(menu.items.allSatisfy { $0.submenu != nil })
    }

    /// Every shortcut in the spec's Menus section, each on exactly one item.
    @Test(arguments: [
        ("Settings…", ",", NSEvent.ModifierFlags.command),
        ("New from Images…", "i", [.command, .shift]),
        ("Open…", "o", .command),
        ("Close", "w", .command),
        ("Save", "s", .command),
        ("Duplicate", "s", [.command, .shift]),
        ("Print…", "p", .command),
        ("Undo", "z", .command),
        ("Redo", "z", [.command, .shift]),
        ("Find…", "f", .command),
        ("Find Next", "g", .command),
        ("Find Previous", "g", [.command, .shift]),
        ("Zoom In", "=", .command),
        ("Zoom Out", "-", .command),
        ("Fit Width", "0", .command),
        ("Organize Pages", "p", [.command, .shift]),
        ("Document Info", "i", .command),
        ("Show Sidebar", "s", [.command, .option]),
        ("Quit PDFoundry", "q", .command),
    ] as [(String, String, NSEvent.ModifierFlags)])
    func shortcuts(_ title: String, _ key: String, _ modifiers: NSEvent.ModifierFlags) {
        let all = items(MainMenu.build())
        let matches = all.filter {
            $0.keyEquivalent == key && $0.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == modifiers
        }
        #expect(matches.count == 1, "\(title): \(matches.map(\.title))")
        #expect(matches.first?.title == title)
    }

    @Test func noShortcutIsUsedTwice() {
        let keyed = items(MainMenu.build()).filter { !$0.keyEquivalent.isEmpty }
        var seen: [String: String] = [:]
        for item in keyed {
            let key = "\(item.keyEquivalent.lowercased())-\(item.keyEquivalentModifierMask.rawValue)"
            #expect(seen[key] == nil, "\(item.title) and \(seen[key] ?? "") share a shortcut")
            seen[key] = item.title
        }
    }

    /// ⇧⌘P is Organize Pages; Page Setup… has no shortcut.
    @Test func pageSetupHasNoShortcut() throws {
        let pageSetup = try #require(item(#selector(NSDocument.runPageLayout(_:)), in: MainMenu.build()))
        #expect(pageSetup.title == "Page Setup…")
        #expect(pageSetup.keyEquivalent.isEmpty)
    }

    @Test func standardItemsAreThere() throws {
        let menu = MainMenu.build()
        let titles = Set(items(menu).map(\.title))
        for title in ["About PDFoundry", "Check for Updates…", "Rename…", "Move To…", "Revert To",
                      "Export as Images…", "Share", "Cut", "Copy", "Paste", "Delete", "Select All", "Actual Size",
                      "Pages", "Contents", "Enter Full Screen", "Minimize", "PDFoundry Help", "Send Feedback",
                      "Website", "Privacy Policy", "Password-protect…", "Remove Password", "Import from iPhone"] {
            #expect(titles.contains(title), "\(title) is missing")
        }
        // AppKit adds Open Recent to the installed menu bar itself (see TestHostHygieneTests).
        let installed = try #require(NSApp.mainMenu?.item(withTitle: "File")?.submenu)
        let recent = try #require(installed.items.first { $0.title == "Open Recent" }?.submenu)
        #expect(recent.items.contains { $0.action == #selector(NSDocumentController.clearRecentDocuments(_:)) })
        // NSDocument's own actions, by their Objective-C names.
        let actions = Dictionary(items(menu).compactMap { item in item.action.map { (item.title, NSStringFromSelector($0)) } },
                                 uniquingKeysWith: { first, _ in first })
        #expect(actions["Save"] == "saveDocument:")
        #expect(actions["Duplicate"] == "duplicateDocument:")
        #expect(actions["Rename…"] == "renameDocument:")
        #expect(actions["Move To…"] == "moveDocument:")
        // One standard item: AppKit turns it into Revert To › Last Saved / Last Opened / Browse All Versions itself.
        #expect(actions["Revert To"] == "revertDocumentToSaved:")
        #expect(items(menu).first { $0.title == "Revert To" }?.submenu == nil)
        #expect(actions["Undo"] == "undo:")
        #expect(actions["Redo"] == "redo:")
        let importItem = try #require(items(menu).first { $0.title == "Import from iPhone" })
        #expect(importItem.identifier == NSMenuItem.importFromDeviceIdentifier)
    }

    /// Tools: the Mac's tool list. Password-protect and Remove Password work on the open document now; the others
    /// go through `MacTools.run`.
    @Test func toolsMenuListsTheTools() throws {
        let tools = try #require(MainMenu.build().items.first { $0.title == "Tools" }?.submenu)
        let titles = tools.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles == ["Create from Images…", "Export as Images…", "Merge PDFs…", "Extract Pages…", "Split PDF…",
                           "Password-protect…", "Remove Password", "Compress…", "Redact…", "Make Searchable…",
                           "Page Numbers…", "Watermark…"])
        let runners = tools.items.filter { $0.action == #selector(AppDelegate.runTool(_:)) }
        #expect(runners.compactMap { $0.representedObject as? PDFTool }.count == runners.count)
        #expect(!runners.compactMap { $0.representedObject as? PDFTool }.contains(.protect))
    }

    // MARK: Undo and Redo

    /// ⌘Z goes to the document's model when no text is being typed in.
    @Test func undoGoesToTheModel() throws {
        let document = try open()
        let (controller, window) = try window(for: document)
        defer { document.close() }
        let model = try #require(document.model)
        let undoItem = NSMenuItem(title: "Undo", action: #selector(DocumentWindow.undo(_:)), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: #selector(DocumentWindow.redo(_:)), keyEquivalent: "Z")
        #expect(!window.validateUserInterfaceItem(undoItem))

        // The menu bar reaches the window's controller through the window.
        #expect(window.nextResponder === controller)
        #expect(model.rotatePages([0], by: 90))
        #expect(window.validateUserInterfaceItem(undoItem))
        #expect(undoItem.title == "Undo")
        window.undo(undoItem)
        #expect(model.document?.page(at: 0)?.rotation == 0)
        #expect(window.validateUserInterfaceItem(redoItem))
        window.redo(redoItem)
        #expect(model.document?.page(at: 0)?.rotation == 90)
    }

    /// While text is being typed (the search field, a form field), ⌘Z and ⇧⌘Z undo the typing, not the document.
    @Test func undoInATextFieldUndoesTheTyping() throws {
        let document = try open()
        let (_, window) = try window(for: document)
        defer { document.close() }
        let model = try #require(document.model)
        #expect(model.rotatePages([0], by: 90))

        let field = NSTextField(string: "")
        field.frame = CGRect(x: 10, y: 10, width: 200, height: 22)
        try #require(window.contentView).addSubview(field)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("hello", replacementRange: editor.selectedRange())
        editor.breakUndoCoalescing()
        #expect(field.stringValue == "hello" || editor.string == "hello")

        let undoItem = NSMenuItem(title: "Undo", action: #selector(DocumentWindow.undo(_:)), keyEquivalent: "z")
        #expect(window.validateUserInterfaceItem(undoItem))
        #expect(window.validateMenuItem(undoItem), "the menu bar asks the window this way")
        #expect(undoItem.title != "Undo", "the title names the typing: \(undoItem.title)")
        window.undo(undoItem)
        #expect(editor.string == "", "the typing is undone")
        #expect(model.document?.page(at: 0)?.rotation == 90, "the document is not")
        #expect(model.canUndo)

        let redoItem = NSMenuItem(title: "Redo", action: #selector(DocumentWindow.redo(_:)), keyEquivalent: "Z")
        #expect(window.validateUserInterfaceItem(redoItem))
        window.redo(redoItem)
        #expect(editor.string == "hello")
        #expect(model.document?.page(at: 0)?.rotation == 90)

        // Out of the text: the document again.
        window.makeFirstResponder(nil)
        window.undo(undoItem)
        #expect(model.document?.page(at: 0)?.rotation == 0)
    }

    // MARK: Window commands

    @Test func findNextAndPreviousWalkTheResults() throws {
        let document = try open(pages: ["apple one", "apple two", "apple three"])
        let (controller, _) = try window(for: document)
        defer { document.close() }
        let next = NSMenuItem(title: "Find Next", action: #selector(DocumentWindowController.findNextMatch(_:)), keyEquivalent: "g")
        let previous = NSMenuItem(title: "Find Previous", action: #selector(DocumentWindowController.findPreviousMatch(_:)), keyEquivalent: "g")
        #expect(!controller.validateMenuItem(next), "nothing found yet")
        controller.state.search("apple")
        #expect(controller.state.searchResults.count == 3)
        #expect(controller.validateMenuItem(next))
        #expect(controller.validateMenuItem(previous))
        let first = controller.state.currentResult
        controller.findNextMatch(next)
        #expect(controller.state.currentResult != first)
        controller.findPreviousMatch(previous)
        #expect(controller.state.currentResult == first)
    }

    /// ⌘F with the toolbar hidden shows it, so the search field can take the cursor.
    @Test func findShowsAHiddenToolbar() throws {
        let document = try open()
        let (controller, window) = try window(for: document)
        defer { document.close() }
        let toolbar = try #require(window.toolbar)
        toolbar.isVisible = false
        controller.focusSearch(nil)
        #expect(toolbar.isVisible)
    }

    @Test func zoomCommandsChangeTheScale() throws {
        let document = try open()
        let (controller, _) = try window(for: document)
        defer { document.close() }
        let model = try #require(document.model)
        // The page view the window shows, laid out in a window of its own.
        let canvas = ReaderCanvasView(model: model)
        let host = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.titled],
                            backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentView = canvas
        defer { TestCanvas.release(host) }
        canvas.layoutSubtreeIfNeeded()
        let pdfView = try #require(model.pdfView)

        controller.actualSize(nil)
        #expect(!pdfView.autoScales)
        #expect(abs(pdfView.scaleFactor - 1) < 0.001)
        controller.zoomInDocument(nil)
        #expect(pdfView.scaleFactor > 1)
        controller.zoomOutDocument(nil)
        controller.zoomOutDocument(nil)
        #expect(pdfView.scaleFactor < 1)
        controller.fitWidth(nil)
        #expect(pdfView.autoScales)
        let fit = NSMenuItem(title: "Fit Width", action: #selector(DocumentWindowController.fitWidth(_:)), keyEquivalent: "0")
        #expect(controller.validateMenuItem(fit))
        #expect(fit.state == .on)
    }

    @Test func sidebarCommands() throws {
        let document = try open()
        let (controller, _) = try window(for: document)
        defer { document.close() }
        let contents = NSMenuItem(title: "Contents", action: #selector(DocumentWindowController.showContentsInSidebar(_:)), keyEquivalent: "")
        let pages = NSMenuItem(title: "Pages", action: #selector(DocumentWindowController.showPagesInSidebar(_:)), keyEquivalent: "")
        controller.showContentsInSidebar(contents)
        #expect(controller.state.sidebarTab == .contents)
        #expect(controller.validateMenuItem(contents))
        #expect(contents.state == .on)
        #expect(controller.validateMenuItem(pages))
        #expect(pages.state == .off)
        controller.showPagesInSidebar(pages)
        #expect(controller.state.sidebarTab == .pages)

        let toggle = NSMenuItem(title: "Show Sidebar", action: #selector(DocumentWindowController.toggleReaderSidebar(_:)), keyEquivalent: "s")
        #expect(controller.validateMenuItem(toggle))
        #expect(toggle.title == "Hide Sidebar", "the sidebar is shown at first")
    }

    @Test func documentCommandsFollowTheModel() throws {
        let document = try open()
        let (controller, _) = try window(for: document)
        defer { document.close() }
        func enabled(_ action: Selector) -> Bool {
            controller.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
        }
        #expect(enabled(#selector(DocumentWindowController.organizePages(_:))))
        #expect(enabled(#selector(DocumentWindowController.protectDocument(_:))))
        #expect(!enabled(#selector(DocumentWindowController.removeDocumentPassword(_:))), "no password yet")
        #expect(enabled(#selector(DocumentWindowController.focusSearch(_:))))
        #expect(enabled(#selector(DocumentWindowController.showDocumentInfo(_:))))

        // Protected: Remove Password, not Protect.
        #expect(try #require(document.model).protect(with: "secret"))
        #expect(!enabled(#selector(DocumentWindowController.protectDocument(_:))))
        #expect(enabled(#selector(DocumentWindowController.removeDocumentPassword(_:))))
    }

    @Test func deleteRemovesTheSelectedMark() throws {
        let document = try open()
        let (controller, _) = try window(for: document)
        defer { document.close() }
        let model = try #require(document.model)
        let page = try #require(model.document?.page(at: 0))
        let delete = NSMenuItem(title: "Delete", action: #selector(DocumentWindowController.delete(_:)), keyEquivalent: "")
        #expect(!controller.validateMenuItem(delete), "nothing selected")
        let mark = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 80, height: 40), forType: .square, withProperties: nil)
        Annotations.tag(mark)
        page.addAnnotation(mark)
        model.selectedAnnotation = AnnotationSelection(annotation: mark, page: page)
        #expect(controller.validateMenuItem(delete))
        controller.delete(delete)
        #expect(!page.annotations.contains { $0 === mark })
        #expect(model.canUndo)
    }

    @Test func printIsAvailable() throws {
        let document = try open()
        defer { document.close() }
        let print = NSMenuItem(title: "Print…", action: #selector(NSDocument.printDocument(_:)), keyEquivalent: "p")
        #expect(document.validateUserInterfaceItem(print))
    }

    // MARK: App-level commands

    /// Tools other than Password-protect go through `MacTools.run`, validated by `MacTools.isAvailable`.
    @Test func toolItemsGoThroughTheEntryPoint() {
        let delegate = AppDelegate()
        for tool in PDFTool.allCases {
            let item = NSMenuItem(title: tool.title, action: #selector(AppDelegate.runTool(_:)), keyEquivalent: "")
            item.representedObject = tool
            #expect(delegate.validateMenuItem(item) == MacTools.isAvailable(tool))
        }
        let bare = NSMenuItem(title: "", action: #selector(AppDelegate.runTool(_:)), keyEquivalent: "")
        #expect(!delegate.validateMenuItem(bare))
    }

    @Test func helpItemsOpenTheirPages() throws {
        let delegate = AppDelegate()
        var opened: [URL] = []
        delegate.openURL = { opened.append($0) }
        let help = try #require(MainMenu.build().items.first { $0.title == "Help" }?.submenu)
        for item in help.items where item.action == #selector(AppDelegate.openLink(_:)) {
            #expect(delegate.validateMenuItem(item))
            delegate.openLink(item)
        }
        #expect(opened == [AppInfo.help, AppInfo.feedback, AppInfo.website, AppInfo.privacy])
    }

    // MARK: Continuity Camera

    @Test func importTakesImagesAndPDFs() {
        let delegate = AppDelegate()
        #expect(delegate.validRequestor(forSendType: nil, returnType: .tiff) === delegate as AnyObject)
        #expect(delegate.validRequestor(forSendType: nil, returnType: .pdf) === delegate as AnyObject)
        #expect(delegate.validRequestor(forSendType: .tiff, returnType: .tiff) == nil, "nothing is sent")
        #expect(delegate.validRequestor(forSendType: nil, returnType: .string) == nil)
    }

    @Test func importedImagesOpenAsAnUntitledDocument() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("PDFoundryTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let image = NSImage(size: NSSize(width: 300, height: 400), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            NSColor.black.setFill(); NSRect(x: 40, y: 40, width: 100, height: 20).fill()
            return true
        }
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([image]))

        let opened = try #require(try ContinuityImport.open(from: pasteboard, display: false))
        defer { opened.close() }
        #expect(opened.fileURL == nil)
        #expect(opened.isDocumentEdited, "closing it asks to save")
        #expect(opened.displayName.hasPrefix("Scan "))
        #expect(!opened.displayName.contains(":"))
        #expect(opened.model?.document?.pageCount == 1)
        #expect(NSDocumentController.shared.documents.contains { $0 === opened })
    }

    @Test func importedPDFOpensAsAnUntitledDocument() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("PDFoundryTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(MarkupFixture.textPDF(["One", "Two"]), forType: .pdf)

        let opened = try #require(try ContinuityImport.open(from: pasteboard, display: false))
        defer { opened.close() }
        #expect(opened.model?.document?.pageCount == 2)
        #expect(opened.fileURL == nil)
    }

    @Test func emptyImportOpensNothing() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("PDFoundryTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("text", forType: .string)
        #expect(try ContinuityImport.open(from: pasteboard, display: false) == nil)
    }

    // MARK: Quit with redaction boxes waiting

    /// A document with boxes waiting is not "edited" (nothing changed yet), so NSDocument's own review on Quit
    /// skips it. Quit asks Apply / Discard / Cancel itself.
    @Test(arguments: [ReaderWindowState.LeaveAnswer.apply, .discard, .cancel])
    func quitAsksAboutWaitingRedactions(_ answer: ReaderWindowState.LeaveAnswer) async throws {
        let document = try open("Quit.pdf")
        let (controller, _) = try window(for: document)
        NSDocumentController.shared.addDocument(document)
        defer {
            try? NSFileVersion.removeOtherVersionsOfItem(at: document.fileURL!)
            document.close()
        }
        document.versionWarning = ScriptedVersionWarning(true)
        let model = try #require(document.model)
        model.addRedaction(CGRect(x: 80, y: 650, width: 100, height: 30), page: 0)
        #expect(!document.isDocumentEdited)

        let delegate = AppDelegate()
        var replies: [Bool] = []
        delegate.replyToTermination = { replies.append($0) }
        delegate.presentDocument = { _ in }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        #expect(model.leaveRequest == .leaveDocument)
        #expect(replies.isEmpty)

        controller.state.answerLeave(answer)
        await waitUntil { !replies.isEmpty }
        #expect(replies == [answer != .cancel])
        #expect(model.pendingRedactionCount == (answer == .cancel ? 1 : 0))
    }

    /// AppKit autosaves before it asks the delegate, so an untitled document changed by Apply at Quit is autosaved
    /// again before the Quit goes on: the draft kept for next launch has the redaction.
    @Test func applyAtQuitAutosavesAnUntitledDocument() async throws {
        let pdf = try #require(PDFDocument(data: MarkupFixture.textPDF(["Secret words here", "Second page"])))
        let document = try PDFoundryDocument(untitled: pdf, name: "Draft")
        let (controller, _) = try window(for: document)
        NSDocumentController.shared.addDocument(document)
        defer {
            if let url = document.autosavedContentsFileURL { try? FileManager.default.removeItem(at: url) }
            document.close()
        }
        let model = try #require(document.model)
        let page = try #require(model.document?.page(at: 0))
        let words = try #require(page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine().first?.bounds(for: page))
        model.addRedaction(words.insetBy(dx: -4, dy: -4), page: 0)

        let delegate = AppDelegate()
        var replies: [Bool] = []
        var draftAtReply: Data?
        delegate.replyToTermination = { proceed in
            replies.append(proceed)
            draftAtReply = document.autosavedContentsFileURL.flatMap { try? Data(contentsOf: $0) }
        }
        delegate.presentDocument = { _ in }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        controller.state.answerLeave(.apply)
        await waitUntil { !replies.isEmpty }
        #expect(replies == [true])
        let draft = try #require(draftAtReply.flatMap(PDFDocument.init(data:)), "autosaved before the reply")
        #expect(draft.pageCount == 2)
        #expect(model.pendingRedactionCount == 0)
        let draftText: String = draft.page(at: 0)?.string ?? ""
        #expect(draftText.isEmpty, "the draft has the redaction (the redacted page is an image): \(draftText)")
        let secondText: String = draft.page(at: 1)?.string ?? ""
        #expect(secondText.contains("Second page"))
    }

    @Test func quitWithoutWaitingRedactionsGoesOn() throws {
        let document = try open("Plain.pdf")
        _ = try window(for: document)
        NSDocumentController.shared.addDocument(document)
        defer { document.close() }
        let delegate = AppDelegate()
        delegate.replyToTermination = { _ in Issue.record("nothing to ask") }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
    }

    /// Two documents with boxes: asked one after the other; a Cancel stops the Quit.
    @Test func quitAsksEachDocumentInTurn() async throws {
        let first = try open("One.pdf"), second = try open("Two.pdf")
        let (firstController, _) = try window(for: first)
        let (secondController, _) = try window(for: second)
        for document in [first, second] { NSDocumentController.shared.addDocument(document) }
        defer { first.close(); second.close() }
        for document in [first, second] {
            document.model?.addRedaction(CGRect(x: 80, y: 650, width: 100, height: 30), page: 0)
        }
        let delegate = AppDelegate()
        var replies: [Bool] = []
        delegate.replyToTermination = { replies.append($0) }
        delegate.presentDocument = { _ in }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        let asked = [first, second].filter { $0.model?.leaveRequest == .leaveDocument }
        #expect(asked.count == 1, "one question at a time")
        let firstAsked = try #require(asked.first)
        (firstAsked === first ? firstController : secondController).state.answerLeave(.discard)
        let other = firstAsked === first ? second : first
        await waitUntil { other.model?.leaveRequest == .leaveDocument }
        #expect(replies.isEmpty)
        (other === first ? firstController : secondController).state.answerLeave(.cancel)
        await waitUntil { !replies.isEmpty }
        #expect(replies == [false])
        #expect(other.model?.pendingRedactionCount == 1)
    }
}
