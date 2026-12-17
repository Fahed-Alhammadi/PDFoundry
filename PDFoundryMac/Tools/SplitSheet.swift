import AppKit
import SwiftUI

/// Split PDF: every page, every N pages, or custom ranges. Split… asks for a folder and writes the parts there as
/// "<name> (part 1).pdf"… without replacing any file, then shows them in the Finder. The source is only read.
struct SplitSheet: View {
    let input: ToolInput
    let close: () -> Void

    @State private var plan: SplitPlan
    @State private var isWorking = false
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
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Split…", action: split)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!plan.canSplit || isWorking)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func split() {
        guard case .success(let parts) = plan.parts, !parts.isEmpty else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            guard let folder = await MacTools.panels.chooseFolder(title: "Split PDF",
                                                                  message: "Choose where to save the parts.") else { return }
            do {
                let data = try MacTools.splitParts(input, into: parts)
                let written = try MacTools.writeParts(data, baseName: input.name, into: folder)
                close()
                NSWorkspace.shared.activateFileViewerSelecting(written)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
