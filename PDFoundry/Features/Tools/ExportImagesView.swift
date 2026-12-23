import PDFKit
import Photos
import SwiftUI

/// Export as Images from the Tools tab: the pictures go to the share sheet (Save to Files, Save Image, AirDrop…).
/// Saving to Photos is the share sheet's own action; the system asks for permission then, not before.
struct ExportImagesView: View {
    let item: PDFItem

    @Environment(\.dismiss) private var dismiss
    @State private var source = ToolSource()
    @State private var plan: ExportPlan?
    @State private var isWorking = false
    /// The work, so Cancel stops it; what it has written so far is removed.
    @State private var task: Task<Void, Never>?
    @State private var progress: (done: Int, total: Int)?
    @State private var shared: [URL]?
    @State private var errorMessage: String?
    /// Save Image was chosen but adding to Photos is turned off: said once the share sheet has closed.
    @State private var photosRefused = false
    @State private var showPhotosRefused = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Export as Images")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            task?.cancel()
                            dismiss()
                        }
                    }
                    if plan != nil {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Export", action: export)
                                .disabled(plan?.summary == nil || isWorking)
                        }
                    }
                }
        }
        .task {
            await source.load(item)
            if let count = source.pageCount { plan = ExportPlan(pageCount: count) }
        }
        .onChange(of: source.pageCount) { _, count in
            if plan == nil, let count { plan = ExportPlan(pageCount: count) }
        }
        .sheet(isPresented: Binding(get: { shared != nil }, set: { if !$0 { finishSharing() } }), onDismiss: sayPhotosRefused) {
            if let shared { ShareSheet(items: shared, onFinish: shareFinished) }
        }
        .alert("Photos access is off", isPresented: $showPhotosRefused) {
            Button("Open Settings", action: openAppSettings)
            Button("OK", role: .cancel) {}
        } message: {
            Text("The pictures weren't saved. Turn on Photos for PDFoundry in Settings, or export again and choose Save to Files.")
        }
        .interactiveDismissDisabled(isWorking)
        .onDisappear { task?.cancel() }
        .alert("Couldn't Export", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if let binding = Binding($plan) {
            form(binding)
        } else {
            source.placeholder(for: item) {}
        }
    }

    private func form(_ plan: Binding<ExportPlan>) -> some View {
        Form {
            Section {
                Picker("Pages", selection: plan.pages) {
                    Text("All pages").tag(ExportPlan.Pages.all)
                    Text("Custom ranges").tag(ExportPlan.Pages.custom)
                }
                .pickerStyle(.segmented)
                if plan.wrappedValue.pages == .custom {
                    TextField("1-3, 5", text: plan.ranges)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            } header: {
                Text("“\(item.name)” · \(plan.wrappedValue.pageCount == 1 ? "1 page" : "\(plan.wrappedValue.pageCount) pages")")
            }

            Section("Format") {
                Picker("Format", selection: plan.png) {
                    Text("PNG").tag(true)
                    Text("JPEG").tag(false)
                }
                .pickerStyle(.segmented)
                Picker("Quality", selection: plan.print) {
                    Text("Screen (150 dpi)").tag(false)
                    Text("Print (300 dpi)").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            Section {
                if isWorking {
                    if let progress {
                        ProgressView("Making picture \(progress.done + 1) of \(progress.total)…", value: Double(progress.done), total: Double(progress.total))
                    } else {
                        ProgressView("Making pictures…")
                    }
                } else if let error = plan.wrappedValue.error {
                    Label(error, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                } else if let summary = plan.wrappedValue.summary {
                    Label(summary, systemImage: "photo.stack")
                }
            } footer: {
                Text("The pictures are named “\(item.name) page 1” and so on. “\(item.name)” stays as it is.")
            }
        }
    }

    private func export() {
        guard let plan, case .success(let pages) = plan.chosen, let data = source.data else { return }
        isWorking = true
        task = Task {
            defer {
                isWorking = false
                progress = nil
            }
            do {
                shared = try await ExportImages.run(data, password: source.password, pages: pages, png: plan.png, dpi: plan.dpi,
                                                    baseName: item.name) { done, total in progress = (done, total) }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }

    /// The share sheet's own action asks for Photos access, and says nothing when the answer is no.
    private func shareFinished(_ activity: UIActivity.ActivityType?, completed: Bool) {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        photosRefused = Self.wasRefused(activity, completed: completed, status: status)
        if shared == nil { sayPhotosRefused() }
    }

    static func wasRefused(_ activity: UIActivity.ActivityType?, completed: Bool, status: PHAuthorizationStatus) -> Bool {
        activity == .saveToCameraRoll && !completed && (status == .denied || status == .restricted)
    }

    private func sayPhotosRefused() {
        guard photosRefused else { return }
        photosRefused = false
        showPhotosRefused = true
    }

    /// The share sheet is done: its temporary pictures are removed.
    private func finishSharing() {
        if let shared { ExportImages.cleanUp(shared) }
        shared = nil
    }
}

/// The system share sheet for one or more files.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    /// The action that was chosen, if any, and whether it finished.
    var onFinish: (UIActivity.ActivityType?, Bool) -> Void = { _, _ in }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { activity, completed, _, _ in onFinish(activity, completed) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
