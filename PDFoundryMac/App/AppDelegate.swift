import AppKit

/// The app: installs the menu bar, starts the updater, answers the app-wide menu items (Tools, Help links), takes Continuity Camera
/// imports when no document window does, and asks about waiting redaction boxes on Quit.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// Opens a web page. Tests record the pages instead.
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// Answers a Quit that waited for the redaction question. Tests record the answer instead (a real reply of
    /// "yes" would quit the test host).
    var replyToTermination: (Bool) -> Void = { NSApplication.shared.reply(toApplicationShouldTerminate: $0) }

    /// Brings a document's window to the front before asking in it. Tests leave the windows off screen.
    var presentDocument: (PDFoundryDocument) -> Void = { $0.showWindows() }

    func applicationWillFinishLaunching(_ notification: Notification) {
        let menu = MainMenu.build()
        NSApp.mainMenu = menu
        NSApp.servicesMenu = menu.items.first?.submenu?.item(withTitle: "Services")?.submenu
        NSApp.windowsMenu = menu.item(withTitle: "Window")?.submenu
        NSApp.helpMenu = menu.item(withTitle: "Help")?.submenu
        // Settings › General › Appearance.
        Appearance.applySaved()
        // Copies shared from documents with no file in an earlier run (the test host may be sharing right now).
        if !Self.isTestHost { PDFoundryDocument.removeSharedCopies() }
        #if DEBUG
        // The test runs' temporary files (they run inside the Debug app) are taken off Open Recent.
        DebugLeftovers.removeTemporaryRecents()
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Updates (Settings › Updates). Never in the test host: tests must not go online.
        if !Self.isTestHost { Updater.shared.start() }
    }

    // MARK: Start window

    /// Whether this run hosts the tests: no start window then (it would cover the test run's windows).
    static var isTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// At launch with no document to open, and when the Dock icon is clicked with no window open, the start window
    /// shows instead of a new empty document (PDFoundry makes no blank PDFs).
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        guard !Self.isTestHost else { return true }
        StartWindowController.shared.showStart()
        return true
    }

    /// Window › PDFoundry.
    @objc func showStartWindow(_ sender: Any?) {
        StartWindowController.shared.showStart()
    }

    // MARK: Settings and About

    /// PDFoundry › Settings… (⌘,).
    @objc func showSettingsWindow(_ sender: Any?) {
        SettingsWindowController.shared.show()
    }

    /// PDFoundry › About PDFoundry.
    @objc func showAboutWindow(_ sender: Any?) {
        AboutWindowController.shared.show()
    }

    /// PDFoundry › Check for Updates…: enabled while Sparkle can check.
    @objc func checkForUpdates(_ sender: Any?) {
        Updater.shared.checkForUpdates()
    }

    // MARK: Quit

    /// Redaction boxes waiting in a document are not an edit (nothing has changed yet), so NSDocument's review of
    /// unsaved documents on Quit passes over them and they would be lost. Each such document asks Apply / Discard /
    /// Cancel in its window, one after the other; Cancel (or an Apply that didn't work) stops the Quit.
    ///
    /// AppKit reviews the edited documents before it asks the delegate, so a document that was asked there (on
    /// closing) has no boxes left by now.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let waiting = NSDocumentController.shared.documents
            .compactMap { $0 as? PDFoundryDocument }
            .filter(\.hasWaitingRedactions)
        guard !waiting.isEmpty else { return .terminateNow }
        ask(waiting) { [self] proceed in
            guard proceed else { return replyToTermination(false) }
            Task { replyToTermination(await Self.autosaveChanged(waiting)) }
        }
        return .terminateLater
    }

    /// AppKit autosaved every document before asking here, so a document the answer changed (Apply on a document with
    /// no file yet, which is not saved by Apply) is autosaved again, or the draft kept for next launch would lack the
    /// redaction. A document with a file was saved by Apply itself. False (Quit stops) when an autosave fails.
    private static func autosaveChanged(_ documents: [PDFoundryDocument]) async -> Bool {
        for document in documents where document.isDocumentEdited {
            do {
                try await document.autosave(withImplicitCancellability: false)
            } catch {
                document.presentError(error)
                return false
            }
        }
        return true
    }

    private func ask(_ documents: [PDFoundryDocument], then done: @escaping (Bool) -> Void) {
        guard let document = documents.first else { return done(true) }
        presentDocument(document)
        document.askAboutWaitingRedactions { [self] proceed in
            if proceed {
                ask(Array(documents.dropFirst()), then: done)
            } else {
                done(false)
            }
        }
    }

    // MARK: Menu items

    /// Tools menu (and File › New from Images…, Export as Images…): runs the item's tool through `MacTools`.
    @objc func runTool(_ sender: NSMenuItem) {
        guard let tool = sender.representedObject as? PDFTool else { return }
        let document = Self.frontDocument
        guard MacTools.isAvailable(tool, in: document) else { return }
        MacTools.run(tool, from: document)
    }

    /// Tools › Password-protect… and Remove Password with no document window in front (the window's controller
    /// answers them when one is): the chosen file opens first, then the question is asked in its window.
    @objc func protectDocument(_ sender: Any?) {
        Task { await MacTools.runInPlace(.protect, on: nil) }
    }

    @objc func removeDocumentPassword(_ sender: Any?) {
        Task { await MacTools.runInPlace(.removePassword, on: nil) }
    }

    /// Help menu: opens the item's page in the browser.
    @objc func openLink(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openURL(url)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(runTool(_:)):
            guard let tool = menuItem.representedObject as? PDFTool else { return false }
            return MacTools.isAvailable(tool, in: Self.frontDocument)
        case #selector(openLink(_:)):
            return menuItem.representedObject is URL
        case #selector(checkForUpdates(_:)):
            return Updater.shared.canCheckForUpdates
        default:
            return true
        }
    }

    private static var frontDocument: PDFoundryDocument? {
        NSDocumentController.shared.currentDocument as? PDFoundryDocument
    }

    // MARK: Continuity Camera (File › Import from iPhone)

    /// Takes images and PDFs back from Continuity Camera when no document window is in front to take them.
    @objc func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                              returnType: NSPasteboard.PasteboardType?) -> AnyObject? {
        ContinuityImport.accepts(sendType: sendType, returnType: returnType) ? self : nil
    }

    @objc func readSelection(from pasteboard: NSPasteboard) -> Bool {
        ContinuityImport.read(from: pasteboard)
    }
}
