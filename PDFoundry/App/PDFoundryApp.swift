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
    }
}

struct RootView: View {
    private enum AppTab: Hashable { case documents, tools, settings }

    @Environment(DocumentStore.self) private var store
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
        .task {
            await store.start()
            interrupted = await Recovery.shared.pending()
        }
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
