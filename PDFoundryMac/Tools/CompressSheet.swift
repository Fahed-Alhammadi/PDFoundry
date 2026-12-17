import AppKit
import SwiftUI

/// Compress: Smaller or Smallest. The compressed copy opens as an untitled "<name> (compressed)" window; the source
/// is only read. Closing the document it came from cancels it.
struct CompressSheet: View {
    let input: ToolInput
    let close: () -> Void

    @State private var level = Compress.Level.smaller
    @State private var task: Task<Void, Never>?
    /// Stops the compressing itself (it may run on the document it came from, apart from `task`).
    @State private var stop: (() -> Void)?
    @State private var message: String?

    private static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ToolSheetHeader(title: "Compress", detail: "“\(input.name)” · \(Self.size(input.data.count))")
            Picker("Size:", selection: $level) {
                ForEach(Compress.Level.allCases, id: \.self) { level in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(level.title)
                        Text(level.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(level)
                }
            }
            .pickerStyle(.radioGroup)
            .disabled(task != nil)
            Text(message ?? "Only pictures are made smaller. Text stays text, and “\(input.name)” stays as it is.")
                .font(.callout)
                .foregroundStyle(message == nil ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if task != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") {
                    stop?()
                    close()
                }
                .keyboardShortcut(.cancelAction)
                Button("Compress", action: compress)
                    .keyboardShortcut(.defaultAction)
                    .disabled(task != nil)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func compress() {
        let input = input
        let level = level
        let work: @MainActor () async throws -> Void = {
            if try await MacTools.compress(input, level: level) == nil {
                message = Compress.noGainMessage
            } else {
                close()
            }
        }
        if let owner = input.owner {
            guard let running = owner.runTool(work) else { return }
            stop = { running.cancel() }
            task = Task { await finish { try await running.value } }
        } else {
            let running = Task { try await work() }
            stop = { running.cancel() }
            task = Task { await finish { try await running.value } }
        }
    }

    private func finish(_ wait: () async throws -> Void) async {
        do {
            try await wait()
        } catch is CancellationError {
            // The document it came from was closed, or Cancel.
        } catch {
            message = error.localizedDescription
        }
        task = nil
        stop = nil
    }
}
