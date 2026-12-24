import SwiftUI

@main
struct PDFoundryApp: App {
    @State private var store = DocumentStore()
    @State private var signatures = SignatureStore()
    @State private var initials = SignatureStore(kind: .initials)

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(signatures)
                .environment(\.initialsStore, initials)
        }
        .commands { MenuCommands() }
    }
}

extension FocusedValues {
    private struct PrintDocument: FocusedValueKey { typealias Value = () -> Void }

    /// Print, while a document is on screen.
    var printDocument: (() -> Void)? {
        get { self[PrintDocument.self] }
        set { self[PrintDocument.self] = newValue }
    }
}

/// Print has a shortcut on a hardware keyboard although it is inside a menu, whose own shortcuts do nothing while it is
/// closed. On iPad it is in the menu bar too.
private struct MenuCommands: Commands {
    @FocusedValue(\.printDocument) private var printDocument

    var body: some Commands {
        CommandGroup(replacing: .printItem) {
            Button("Print") { printDocument?() }
                .keyboardShortcut("p")
                .disabled(printDocument == nil)
        }
    }
}

struct RootView: View {
    private enum AppTab: Hashable { case documents, tools, settings }

    @Environment(DocumentStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(SettingsKey.appearance) private var appearance = Appearance.system
    @State private var tab = AppTab.documents
    /// Saves cut short last time (the app stopped while a file was being overwritten), asked about one by one.
    @State private var interrupted: [Recovery.Pending] = []

    var body: some View {
        TabView(selection: $tab) {
            Tab("Documents", systemImage: "doc.on.doc.fill", value: AppTab.documents) {
                LibraryView()
            }
            Tab("Tools", systemImage: "square.grid.2x2.fill", value: AppTab.tools) {
                ToolsView()
            }
            Tab("Settings", systemImage: "gearshape.fill", value: AppTab.settings) {
                SettingsView()
            }
        }
        .preferredColorScheme(appearance.colorScheme)
        .onOpenURL { url in
            tab = .documents
            store.openExternal(url)
        }
        // A tool on the Tools tab opened a document in the reader: the reader lives on the Documents tab.
        .onChange(of: store.pendingOpen) { _, url in
            if url != nil { tab = .documents }
        }
        .alert(interruptedTitle, isPresented: Binding(get: { !interrupted.isEmpty }, set: { if !$0, !interrupted.isEmpty { interrupted.removeFirst() } })) {
            if let first = interrupted.first {
                if first.changedSince {
                    // The file was changed after that save: keeping it is the safe choice.
                    Button("Keep Current File") { Recovery.shared.discard(first) }
                        .keyboardShortcut(.defaultAction)
                    Button("Restore Previous Version", role: .destructive) { restore(first) }
                } else {
                    Button("Restore Previous Version") { restore(first) }
                    Button("Keep Current File", role: .cancel) { Recovery.shared.discard(first) }
                }
            }
        } message: {
            Text(interruptedMessage)
        }
        // A reader that closed before its last edits could be saved: they are still in memory.
        .alert(unsavedTitle, isPresented: Bindable(store).showUnsaved) {
            Button("Show Document") {
                tab = .documents
                if let reader = store.unsavedReader { store.show(reader.openedURL) }
            }
        } message: {
            Text((store.unsavedReader.flatMap { $0.saveProblem?.message($0.title) } ?? "") + " Open it again to choose what to do.")
        }
        .onChange(of: scenePhase) { _, phase in
            // Saves of closed readers that ran out of time in the background carry on.
            if phase == .active { Task { await store.settleReaders() } }
        }
        .task {
            await store.start()
            interrupted = await Recovery.shared.pending()
        }
    }

    private var unsavedTitle: String {
        "Your edits to “\(store.unsavedReader?.title ?? "")” aren't saved"
    }

    private var interruptedTitle: String {
        "A save of “\(interrupted.first?.record.name ?? "")” was interrupted."
    }

    private var interruptedMessage: String {
        guard let first = interrupted.first else { return "" }
        if first.target == nil {
            return "The file can't be found now. Restoring keeps the previous version as a new document in PDFoundry."
        }
        if first.changedSince {
            return "The file has changed since then, perhaps in another app or on another device. Restoring would replace those changes with the version from before that save."
        }
        return "The file may be incomplete. You can put back the version from before that save."
    }

    private func restore(_ pending: Recovery.Pending) {
        if Recovery.shared.restore(pending) {
            Task { await store.refresh() }
            return
        }
        // The file is gone or can't be written: the previous version is kept in PDFoundry instead.
        guard let data = Recovery.shared.previousData(of: pending) else { return }
        Task {
            if (try? await store.saveRecovered(data, named: pending.record.name)) != nil { Recovery.shared.discard(pending) }
        }
    }
}
