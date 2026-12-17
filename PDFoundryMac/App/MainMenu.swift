import AppKit

/// The menu bar: PDFoundry, File, Edit, View, Tools, Window, Help, with the shortcuts the Electron app had.
///
/// Every item goes to the first responder, so it is answered by whatever is in front: the text being typed in, the
/// document window (`DocumentWindow`, `DocumentWindowController`), the document (`PDFoundryDocument`), the
/// document controller, or the app delegate. An item nobody answers is disabled by AppKit: Check for Updates…
/// (Task 13) and Settings… (Task 12) until those are built.
enum MainMenu {
    static func build() -> NSMenu {
        let bar = NSMenu(title: "Main Menu")
        for menu in [appMenu(), fileMenu(), editMenu(), viewMenu(), toolsMenu(), windowMenu(), helpMenu()] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            bar.addItem(item)
        }
        return bar
    }

    /// Selectors answered by objects built in later tasks (no target yet: the item stays disabled).
    static let checkForUpdates = NSSelectorFromString("checkForUpdates:")
    static let showSettings = NSSelectorFromString("showSettingsWindow:")

    // MARK: Menus

    private static func appMenu() -> NSMenu {
        let name = AppInfo.name
        let menu = NSMenu(title: name)
        menu.addItem(item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        menu.addItem(item("Check for Updates…", checkForUpdates))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", showSettings, ","))
        menu.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        menu.addItem(services)
        menu.addItem(.separator())
        menu.addItem(item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(tool(.photos, title: "New from Images…", "i", [.command, .shift]))
        // AppKit fills this item with the nearby iPhones and iPads (Take Photo, Scan Documents, Add Sketch).
        let importItem = NSMenuItem(title: "Import from iPhone", action: nil, keyEquivalent: "")
        importItem.identifier = NSMenuItem.importFromDeviceIdentifier
        menu.addItem(importItem)
        menu.addItem(.separator())
        menu.addItem(item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"))
        // NSDocumentController fills the menu that holds Clear Menu with the recent files.
        let recent = NSMenu(title: "Open Recent")
        recent.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentItem.submenu = recent
        menu.addItem(recentItem)
        menu.addItem(.separator())
        menu.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w"))
        // Save keeps a version (autosave in place); Duplicate replaces Save As, the Apple way.
        menu.addItem(item("Save", #selector(NSDocument.save(_:)), "s"))
        menu.addItem(item("Duplicate", #selector(NSDocument.duplicate(_:)), "s", [.command, .shift]))
        menu.addItem(item("Rename…", #selector(NSDocument.rename(_:))))
        menu.addItem(item("Move To…", #selector(NSDocument.move(_:))))
        // One standard item: AppKit makes it Revert To › Last Saved / Last Opened / Browse All Versions. The document
        // asks about waiting redaction boxes first (revertToSaved / browseVersions overrides).
        menu.addItem(item("Revert To", #selector(NSDocument.revertToSaved(_:))))
        menu.addItem(.separator())
        menu.addItem(tool(.exportImages, title: "Export as Images…"))
        menu.addItem(.separator())
        // The document controller builds the Share menu for the front document.
        menu.addItem(NSDocumentController.shared.standardShareMenuItem())
        menu.addItem(.separator())
        // ⇧⌘P is Organize Pages (as in the Electron app), so Page Setup has no shortcut.
        menu.addItem(item("Page Setup…", #selector(NSDocument.runPageLayout(_:))))
        menu.addItem(item("Print…", #selector(NSDocument.printDocument(_:)), "p"))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(item("Undo", #selector(DocumentWindow.undo(_:)), "z"))
        menu.addItem(item("Redo", #selector(DocumentWindow.redo(_:)), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        menu.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        menu.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        menu.addItem(item("Delete", #selector(NSText.delete(_:))))
        menu.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        menu.addItem(.separator())
        let find = NSMenu(title: "Find")
        find.addItem(item("Find…", #selector(DocumentWindowController.focusSearch(_:)), "f"))
        find.addItem(item("Find Next", #selector(DocumentWindowController.findNextMatch(_:)), "g"))
        find.addItem(item("Find Previous", #selector(DocumentWindowController.findPreviousMatch(_:)), "g", [.command, .shift]))
        let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        findItem.submenu = find
        menu.addItem(findItem)
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(item("Zoom In", #selector(DocumentWindowController.zoomInDocument(_:)), "="))
        menu.addItem(item("Zoom Out", #selector(DocumentWindowController.zoomOutDocument(_:)), "-"))
        menu.addItem(item("Actual Size", #selector(DocumentWindowController.actualSize(_:))))
        menu.addItem(item("Fit Width", #selector(DocumentWindowController.fitWidth(_:)), "0"))
        menu.addItem(.separator())
        menu.addItem(item("Show Sidebar", #selector(DocumentWindowController.toggleReaderSidebar(_:)), "s", [.command, .option]))
        menu.addItem(item("Pages", #selector(DocumentWindowController.showPagesInSidebar(_:))))
        menu.addItem(item("Contents", #selector(DocumentWindowController.showContentsInSidebar(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Organize Pages", #selector(DocumentWindowController.organizePages(_:)), "p", [.command, .shift]))
        menu.addItem(item("Document Info", #selector(DocumentWindowController.showDocumentInfo(_:)), "i"))
        menu.addItem(.separator())
        menu.addItem(item("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option]))
        menu.addItem(item("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        return menu
    }

    /// The Mac's tools, in the Tools catalog's groups. Scan is File › Import from iPhone on the Mac.
    private static func toolsMenu() -> NSMenu {
        let menu = NSMenu(title: "Tools")
        menu.addItem(tool(.photos, title: "Create from Images…"))
        menu.addItem(tool(.exportImages))
        menu.addItem(.separator())
        menu.addItem(tool(.merge))
        menu.addItem(tool(.extract))
        menu.addItem(tool(.split))
        menu.addItem(.separator())
        // These two work on the open document (DocumentWindowController), or on a chosen file (AppDelegate).
        menu.addItem(item("Password-protect…", #selector(DocumentWindowController.protectDocument(_:))))
        menu.addItem(item("Remove Password", #selector(DocumentWindowController.removeDocumentPassword(_:))))
        menu.addItem(tool(.compress))
        menu.addItem(tool(.redact))
        menu.addItem(.separator())
        menu.addItem(tool(.makeSearchable))
        menu.addItem(tool(.pageNumbers))
        menu.addItem(tool(.watermark))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        // The start window (recent and pinned files, Tools).
        menu.addItem(item(AppInfo.name, #selector(AppDelegate.showStartWindow(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }

    private static func helpMenu() -> NSMenu {
        let menu = NSMenu(title: "Help")
        menu.addItem(link("\(AppInfo.name) Help", AppInfo.help, "?"))
        menu.addItem(link("Send Feedback", AppInfo.feedback))
        menu.addItem(.separator())
        menu.addItem(link("Website", AppInfo.website))
        menu.addItem(link("Privacy Policy", AppInfo.privacy))
        return menu
    }

    // MARK: Items

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
        return item
    }

    /// An item that runs `tool` through `AppDelegate.runTool(_:)` → `MacTools`.
    private static func tool(_ tool: PDFTool, title: String? = nil, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = item(title ?? tool.title + "…", #selector(AppDelegate.runTool(_:)), key, modifiers)
        item.representedObject = tool
        return item
    }

    private static func link(_ title: String, _ url: URL, _ key: String = "") -> NSMenuItem {
        let item = item(title, #selector(AppDelegate.openLink(_:)), key)
        item.representedObject = url
        return item
    }
}
