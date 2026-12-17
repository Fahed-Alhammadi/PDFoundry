import AppKit
import SwiftUI

/// The Automatic updates setting (global rule §15): on by default. Off means PDFoundry looks for a new version only
/// when asked. `Updater` reads it.
enum UpdateSettings {
    static let key = "autoUpdate"

    static func isAutomatic(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

extension Appearance {
    /// The look the app is forced to, or nil to follow the system.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// The choice saved in Settings › General (System when nothing or something unknown is saved).
    static func saved(in defaults: UserDefaults = .standard) -> Appearance {
        defaults.string(forKey: SettingsKey.appearance).flatMap(Appearance.init(rawValue:)) ?? .system
    }

    /// Applies the saved choice to every window of the app.
    static func applySaved(_ defaults: UserDefaults = .standard) {
        NSApp.appearance = saved(in: defaults).nsAppearance
    }
}

/// PDFoundry › Settings… (⌘,): the standard Mac settings window with General, Signatures and Updates as toolbar tabs.
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController(library: .shared)

    private let tabs = NSTabViewController()

    /// `library`: the saved signatures shown (tests pass one in a temporary folder).
    init(library: SignatureLibrary) {
        tabs.tabStyle = .toolbar
        tabs.canPropagateSelectedChildViewControllerTitle = true
        for (title, symbol, view) in [
            ("General", "gearshape", AnyView(GeneralSettingsView())),
            ("Signatures", "signature", AnyView(SignatureSettingsView(library: library))),
            ("Updates", "arrow.down.circle", AnyView(UpdateSettingsView())),
        ] {
            let host = NSHostingController(rootView: view)
            host.sizingOptions = .preferredContentSize
            host.title = title
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("Settings")
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var tabTitles: [String] { tabs.tabViewItems.map(\.label) }

    func show() {
        guard let window else { return }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }
}

// MARK: General

private struct GeneralSettingsView: View {
    @AppStorage(SettingsKey.appearance) private var appearance = Appearance.system
    @AppStorage("markup.highlightColor") private var highlightName = "Yellow"

    var body: some View {
        Form {
            Picker("Appearance", selection: $appearance) {
                ForEach(Appearance.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Highlight colour", selection: $highlightName) {
                ForEach(MarkupRow.highlights, id: \.name) { entry in
                    Label {
                        Text(entry.name)
                    } icon: {
                        Image(nsImage: Self.swatch(entry.color))
                    }
                    .tag(entry.name)
                }
            }
            Text("The colour Highlight uses in Markup. You can change it there for each highlight too.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 210)
        .onChange(of: appearance) { NSApp.appearance = appearance.nsAppearance }
    }

    /// A small round sample of a highlight colour, for the menu.
    private static func swatch(_ color: NSColor) -> NSImage {
        let image = NSImage(size: CGSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            NSColor.black.withAlphaComponent(0.25).setStroke()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
            return true
        }
        return image
    }
}

// MARK: Signatures

/// Saved signatures and initials: add one (draw it or choose an image, on the same sheet as in a document, in its
/// Save mode) or delete one. They are the same files the document windows use.
private struct SignatureSettingsView: View {
    let library: SignatureLibrary
    @State private var adding: Adding?

    private struct Adding: Identifiable {
        let kind: SignatureKind
        var start: SignatureSheetModel.Screen?
        var file: URL?
        let id = UUID()
    }

    var body: some View {
        Form {
            ForEach([SignatureKind.signature, .initials]) { kind in
                Section(kind == .signature ? "Signatures" : "Initials") {
                    SavedGrid(store: library.store(for: kind))
                    HStack {
                        Button(kind.newTitle + "…") { adding = Adding(kind: kind, start: .pad) }
                        Button("Choose Image…") { chooseImage(kind) }
                            .help("Use a picture of your \(kind == .initials ? "initials" : "signature"). The paper is removed automatically.")
                    }
                }
            }
            Text("Signatures and initials are stored only on this Mac. Right-click one to delete it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 480)
        .sheet(item: $adding) { adding in
            SignatureSheet(store: library.store(for: adding.kind), purpose: .save, start: adding.start,
                           opening: adding.file) { _ in }
        }
    }

    /// Asks for the picture first, then shows its preview on the signature sheet (Save mode).
    private func chooseImage(_ kind: SignatureKind) {
        let panel = SignatureSheet.imagePanel(for: kind)
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            adding = Adding(kind: kind, start: nil, file: url)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            panel.begin(completionHandler: done)
        }
    }
}

/// The saved items of one store, as tiles with Delete (hover button and right-click menu).
private struct SavedGrid: View {
    let store: SignatureStore
    @State private var hovered: URL?

    var body: some View {
        if store.signatures.isEmpty {
            Text(store.kind == .initials ? "No saved initials." : "No saved signatures.")
                .foregroundStyle(.secondary)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                ForEach(store.signatures) { signature in
                    Image(nsImage: signature.image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .padding(8)
                        // Always white, like paper, so black ink shows in Dark Mode too.
                        .background(.white, in: .rect(cornerRadius: 8))
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
                        .overlay(alignment: .topTrailing) {
                            if hovered == signature.url {
                                Button("Delete", systemImage: "trash") { store.delete(signature) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(.gray)
                                    .padding(4)
                                    .help("Delete")
                            }
                        }
                        .onHover { inside in hovered = inside ? signature.url : (hovered == signature.url ? nil : hovered) }
                        .contextMenu {
                            Button("Delete", role: .destructive) { store.delete(signature) }
                        }
                        .accessibilityElement()
                        .accessibilityLabel(store.kind == .initials ? "Saved initials" : "Saved signature")
                        .accessibilityAction(named: "Delete") { store.delete(signature) }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

// MARK: Updates

private struct UpdateSettingsView: View {
    @AppStorage(UpdateSettings.key) private var automatic = true
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Form {
            Toggle("Automatic updates", isOn: $automatic)
            Text(automatic
                 ? "PDFoundry looks for a new version once a day and downloads it in the background. It is installed when you quit PDFoundry or choose to install it now. PDFoundry never restarts by itself."
                 : "Off. PDFoundry looks for a new version only when you choose Check Now or Check for Updates.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            LabeledContent("Installed", value: AboutContent.versionLabel)
            LabeledContent("Last checked", value: Updater.lastCheckedText(updater.lastUpdateCheckDate))
            HStack {
                Spacer()
                Button("Check Now") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
            Text("Checking for updates is the only time PDFoundry uses the internet. Your documents are never sent anywhere.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 330)
        .onAppear { updater.refreshLastCheck() }
    }
}
