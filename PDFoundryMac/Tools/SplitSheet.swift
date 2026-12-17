import AppKit
import SwiftUI

/// Split PDF: every page, every N pages, or custom ranges. Split… asks for a folder and writes the parts there as
/// "<name> (part 1).pdf"… without replacing any file, then shows them in the Finder. The source is only read.
struct SplitSheet: View {
    let input: ToolInput
    let close: () -> Void

    @State private var plan: SplitPlan
    @State private var task: Task<Void, Never>?
    /// This sheet's window, for the folder panel's sheet.
    @State private var sheetWindow: NSWindow?
    private var isWorking: Bool { task != nil }
    @State private var errorMessage: String?

    init(input: ToolInput, close: @escaping () -> Void) {
        self.input = input
        self.close = close
        _plan = State(initialValue: SplitPlan(pageCount: input.pageCount))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ToolSheetHeader(title: "Split PDF", detail: input.summary)
            Picker("Split:", selection: $plan.mode) {
                ForEach(SplitPlan.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
            switch plan.mode {
            case .everyN:
                Stepper(value: $plan.n, in: 1...max(1, plan.pageCount)) {
                    Text(plan.n == 1 ? "Every page" : "Every \(plan.n) pages").monospacedDigit()
                }
            case .custom:
                TextField("Ranges:", text: $plan.ranges, prompt: Text("1-3, 4-6, 9"))
                    .textFieldStyle(.roundedBorder)
            case .everyPage:
                EmptyView()
            }
            Group {
                if let error = plan.error {
                    Label(error, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                } else if let summary = plan.summary {
                    Text(summary + " “\(input.name)” stays as it is.").foregroundStyle(.secondary)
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
                Button("Split…", action: split)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!plan.canSplit || isWorking)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(WindowReader { window in Task { @MainActor in sheetWindow = window } })
    }

    private func split() {
        guard case .success(let parts) = plan.parts, !parts.isEmpty else { return }
        let input = input
        let window = sheetWindow
        task = Task {
            defer { task = nil }
            do {
                guard let written = try await MacTools.split(input, into: parts, on: window) else { return }
                guard !Task.isCancelled else { return }
                close()
                NSWorkspace.shared.activateFileViewerSelecting(written)
            } catch is CancellationError {
                // Cancel: nothing was written.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
