import AppKit

/// The document window's toolbar: sidebar, the modes (Markup, Fill & Sign, Pages), Undo and Redo, Find and
/// Document Info. Customizable like any Mac toolbar; the arrangement is remembered.
final class ReaderToolbar: NSObject, NSToolbarDelegate, NSSearchFieldDelegate, NSSharingServicePickerToolbarItemDelegate {
    static let sidebar = NSToolbarItem.Identifier("sidebar")
    static let markup = NSToolbarItem.Identifier("markup")
    static let fillSign = NSToolbarItem.Identifier("fillSign")
    static let pages = NSToolbarItem.Identifier("pages")
    static let undo = NSToolbarItem.Identifier("undo")
    static let redo = NSToolbarItem.Identifier("redo")
    static let find = NSToolbarItem.Identifier("find")
    static let info = NSToolbarItem.Identifier("info")
    static let share = NSToolbarItem.Identifier("share")

    /// The toolbar's own items, in their default order.
    static let itemIdentifiers = [sidebar, markup, fillSign, pages, undo, redo, find, share, info]

    let toolbar: NSToolbar
    private weak var controller: DocumentWindowController?
    /// The items in the window's toolbar, made once, so their state can be set at any time.
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    init(controller: DocumentWindowController) {
        self.controller = controller
        toolbar = NSToolbar(identifier: "DocumentWindow")
        super.init()
        for identifier in Self.itemIdentifiers { items[identifier] = makeItem(identifier) }
        toolbar.delegate = self
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        toolbar.displayMode = .iconOnly
    }

    func item(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        items[identifier]
    }

    var searchField: NSSearchField? {
        (items[Self.find] as? NSSearchToolbarItem)?.searchField
    }

    // MARK: NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.sidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.markup, Self.fillSign, Self.pages, .space,
         Self.undo, Self.redo, .space, Self.find, Self.share, Self.info]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.itemIdentifiers + [.sidebarTrackingSeparator, .flexibleSpace, .space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        // The customization palette gets its own copies, so the window's items stay where they are.
        flag ? items[identifier] : makeItem(identifier)
    }

    // MARK: Items

    private func makeItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        switch identifier {
        case Self.sidebar:
            return button(identifier, "Sidebar", symbol: "sidebar.left", help: "Show or hide the sidebar",
                          action: #selector(DocumentWindowController.toggleReaderSidebar(_:)))
        case Self.markup:
            return toggle(identifier, "Markup", symbol: "pencil.tip.crop.circle", help: "Highlight, draw, add shapes and comments",
                          action: #selector(DocumentWindowController.toggleMarkup(_:)))
        case Self.fillSign:
            return toggle(identifier, "Fill & Sign", symbol: "signature", help: "Sign, add text, dates and marks",
                          action: #selector(DocumentWindowController.toggleFillSign(_:)))
        case Self.pages:
            return button(identifier, "Pages", symbol: "square.grid.2x2", help: "Organize pages",
                          action: #selector(DocumentWindowController.organizePages(_:)))
        case Self.undo:
            return button(identifier, "Undo", symbol: "arrow.uturn.backward", help: "Undo",
                          action: #selector(DocumentWindowController.undoEdit(_:)))
        case Self.redo:
            return button(identifier, "Redo", symbol: "arrow.uturn.forward", help: "Redo",
                          action: #selector(DocumentWindowController.redoEdit(_:)))
        case Self.find:
            let item = NSSearchToolbarItem(itemIdentifier: identifier)
            item.label = "Find"
            item.paletteLabel = "Find"
            item.toolTip = "Find text in the document"
            item.searchField.placeholderString = "Find"
            item.searchField.sendsWholeSearchString = false
            item.searchField.delegate = self
            item.searchField.target = self
            item.searchField.action = #selector(searchChanged(_:))
            item.preferredWidthForSearchField = 200
            return item
        case Self.share:
            // The document is the only item, so the picker asks it to share itself (`PDFoundryDocument.share`).
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: identifier)
            item.label = "Share"
            item.paletteLabel = "Share"
            item.toolTip = "Share this document"
            item.delegate = self
            return item
        case Self.info:
            return button(identifier, "Info", symbol: "info.circle", help: "Document Info",
                          action: #selector(DocumentWindowController.showDocumentInfo(_:)))
        default:
            return nil
        }
    }

    private func button(_ identifier: NSToolbarItem.Identifier, _ label: String, symbol: String, help: String,
                        action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = help
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        item.target = controller
        item.action = action
        // The controller sets each item's state as the document changes.
        item.autovalidates = false
        return item
    }

    /// A mode button that stays pressed while its mode is on.
    private func toggle(_ identifier: NSToolbarItem.Identifier, _ label: String, symbol: String, help: String,
                        action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = help
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
                              target: controller, action: action)
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .toolbar
        button.setAccessibilityLabel(label)
        button.toolTip = help
        item.view = button
        let menuItem = NSMenuItem(title: label, action: action, keyEquivalent: "")
        menuItem.target = controller
        item.menuFormRepresentation = menuItem
        item.autovalidates = false
        return item
    }

    /// Turns an item on or off, and (for a mode) shows it pressed or not.
    func set(_ identifier: NSToolbarItem.Identifier, enabled: Bool, on: Bool? = nil) {
        guard let item = items[identifier] else { return }
        item.isEnabled = enabled
        if let button = item.view as? NSButton {
            button.isEnabled = enabled
            if let on { button.state = on ? .on : .off }
        }
    }

    // MARK: Share

    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        guard let document = controller?.document as? PDFoundryDocument else { return [] }
        return [document]
    }

    // MARK: Search

    @objc private func searchChanged(_ field: NSSearchField) {
        controller?.state.search(field.stringValue)
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        controller?.state.search("")
    }
}
