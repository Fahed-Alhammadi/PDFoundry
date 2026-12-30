import SwiftUI

struct SettingsView: View {
    @Environment(DocumentStore.self) private var store
    @Environment(SignatureStore.self) private var signatures
    @Environment(\.initialsStore) private var initials
    @AppStorage(SettingsKey.appearance) private var appearance = Appearance.system
    @AppStorage(SettingsKey.horizontalScroll) private var horizontalScroll = false

    /// Documents kept in PDFoundry's own folder (files opened from elsewhere take no space here).
    private var kept: [PDFItem] { store.items.filter { !$0.isExternal } }

    private var storageUsed: String {
        ByteCountFormatter.string(fromByteCount: kept.reduce(0) { $0 + $1.size }, countStyle: .file)
    }

    var body: some View {
        NavigationStack {
            PanelList {
                Section {
                    Picker(selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                    } label: {
                        SettingsLabel("Appearance", symbol: "circle.lefthalf.filled", tile: .coal)
                    }
                    Toggle(isOn: $horizontalScroll) {
                        SettingsLabel("Scroll Pages Sideways", symbol: "arrow.left.and.right", tile: .coal)
                    }
                }

                Section {
                    NavigationLink {
                        SavedSignaturesView()
                    } label: {
                        SettingsLabel("Signatures", symbol: "signature", tile: .ember)
                            .badge(signatures.signatures.count)
                    }
                    if let initials {
                        NavigationLink {
                            SavedSignaturesView()
                                .environment(initials)
                        } label: {
                            SettingsLabel("Initials", symbol: "character", tile: .ember)
                                .badge(initials.signatures.count)
                        }
                    }
                    LabeledContent {
                        Text("\(kept.count) · \(storageUsed)")
                    } label: {
                        SettingsLabel("Documents", symbol: "internaldrive.fill", tile: .coal)
                    }
                } footer: {
                    Text("Documents kept in PDFoundry are stored on this device, in the PDFoundry folder of the Files app. Files you open from elsewhere stay where they are.")
                }

                Section {
                    NavigationLink {
                        AboutView()
                    } label: {
                        SettingsLabel("About \(AppInfo.name)", symbol: "info", tile: .coal)
                    }
                }
            }
            .onField()
            .navigationTitle("Settings")
        }
    }
}

/// A Settings row label: a white symbol on a coloured rounded tile.
struct SettingsLabel: View {
    let title: String
    let symbol: String
    let tile: Tile

    init(_ title: String, symbol: String, tile: Tile) {
        self.title = title
        self.symbol = symbol
        self.tile = tile
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            SymbolTile(symbol: symbol, tile: tile, side: 30)
        }
    }
}

/// The saved signatures or the saved initials, whichever store is in the environment.
private struct SavedSignaturesView: View {
    @Environment(SignatureStore.self) private var signatures
    @State private var showPad = false
    @State private var imageSource: SignatureImageSource?
    @State private var picked: PickedSignatureImage?

    private var isInitials: Bool { signatures.kind == .initials }

    var body: some View {
        Group {
            if signatures.signatures.isEmpty {
                ContentUnavailableView {
                    Label(isInitials ? "No Initials" : "No Signatures", systemImage: isInitials ? "characters.uppercase" : "signature")
                } description: {
                    Text(isInitials ? "Draw your initials once, or use a picture of them, and reuse them in any document."
                         : "Draw your signature once, or use a picture of it, and reuse it in any document.")
                } actions: {
                    Button(signatures.kind.newTitle) { showPad = true }
                        .buttonStyle(.glassProminent)
                    ChooseSignatureImageMenu(source: $imageSource)
                        .buttonStyle(.glass)
                }
            } else {
                SignatureList()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onField()
        .navigationTitle(isInitials ? "Initials" : "Signatures")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ChooseSignatureImageMenu(source: $imageSource)
                Button(signatures.kind.newTitle, systemImage: "plus") { showPad = true }
            }
        }
        .signatureImagePicker(source: $imageSource) { picked = $0 }
        .navigationDestination(item: $picked) { picked in
            SignatureImagePreview(picked: picked, purpose: .save) { _ in self.picked = nil }
        }
        .sheet(isPresented: $showPad) {
            SheetStack {
                SignaturePad { _ in showPad = false }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showPad = false }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
    }
}
