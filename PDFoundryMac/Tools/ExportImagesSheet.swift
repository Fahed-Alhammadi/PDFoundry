import AppKit
import SwiftUI

/// Export as Images: which pages, PNG or JPEG, screen or print resolution. Export… asks for a folder and writes the
/// pictures there ("<name> page 1.png"…) without replacing any file, then shows them in the Finder.
struct ExportImagesSheet: View {
    let input: ToolInput
    let close: () -> Void

    @State private var plan: ExportPlan
    @State private var task: Task<Void, Never>?
    /// This sheet's window, for the folder panel's sheet.
    @State private var sheetWindow: NSWindow?
    private var isWorking: Bool { task != nil }
    @State private var errorMessage: String?

    init(input: ToolInput, close: @escaping () -> Void) {
        self.input = input
        self.close = close
        _plan = State(initialValue: ExportPlan(pageCount: input.pageCount))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ToolSheetHeader(title: "Export as Images", detail: input.summary)
            Form {
                Picker("Pages:", selection: $plan.pages) {
                    Text("All pages").tag(ExportPlan.Pages.all)
                    Text("Custom ranges").tag(ExportPlan.Pages.custom)
                }
                .pickerStyle(.radioGroup)
                if plan.pages == .custom {
                    TextField("Ranges:", text: $plan.ranges, prompt: Text("1-3, 5"))
                }
                Picker("Format:", selection: $plan.png) {
                    Text("PNG").tag(true)
                    Text("JPEG").tag(false)
                }
                .pickerStyle(.segmented)
                Picker("Quality:", selection: $plan.print) {
                    Text("Screen (150 dpi)").tag(false)
                    Text("Print (300 dpi)").tag(true)
                }
                .pickerStyle(.radioGroup)
            }
            Group {
                if let error = plan.error {
                    Label(error, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                } else if let summary = plan.summary {
                    Text(summary + " They are named “\(input.name) page 1” and so on.").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                // Stops the work too: nothing is written after Cancel.
                Button("Cancel") {
                    task?.cancel()
                    close()
                }
                .keyboardShortcut(.cancelAction)
                Button("Export…", action: export)
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.summary == nil || isWorking)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(WindowReader { window in Task { @MainActor in sheetWindow = window } })
    }

    private func export() {
        guard case .success(let pages) = plan.chosen, !pages.isEmpty else { return }
        let plan = plan
        let input = input
        let window = sheetWindow
        task = Task {
            defer { task = nil }
            do {
                guard let written = try await MacTools.exportImages(input, pages: pages, png: plan.png, dpi: plan.dpi,
                                                                    on: window) else { return }
                guard !Task.isCancelled else { return }
                close()
                NSWorkspace.shared.activateFileViewerSelecting(written)
            } catch is CancellationError {
                // Cancel: nothing was put in the folder.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
