import AppKit
import SwiftUI

/// Merge PDFs: the files in the order they will be joined (drag to reorder, or the arrows), more can be added. The
/// result opens as a new untitled "Merged Document"; the files themselves are only read.
struct MergeSheet: View {
    @State var inputs: [ToolInput]
    let close: () -> Void

    @State private var selection: Int?
    @State private var errorMessage: String?

    private var totalPages: Int { inputs.reduce(0) { $0 + $1.pageCount } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ToolSheetHeader(title: "Merge PDFs", detail: "The files are joined in this order into a new document. They stay as they are.")
            List(selection: $selection) {
                ForEach(Array(inputs.enumerated()), id: \.offset) { index, input in
                    HStack {
                        Image(systemName: "doc.richtext")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(input.name).lineLimit(1)
                        Spacer()
                        Text(input.pageCount == 1 ? "1 page" : "\(input.pageCount) pages")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .tag(index)
                }
                .onMove { from, to in
                    inputs.move(fromOffsets: from, toOffset: to)
                    selection = nil
                }
            }
            .frame(height: 220)
            .listStyle(.bordered)
            HStack(spacing: 8) {
                Button("Add Files…", systemImage: "plus", action: addFiles)
                Button("Move Up", systemImage: "arrow.up") { move(by: -1) }
                    .labelStyle(.iconOnly)
                    .disabled((selection ?? 0) == 0)
                Button("Move Down", systemImage: "arrow.down") { move(by: 1) }
                    .labelStyle(.iconOnly)
                    .disabled(selection == nil || selection == inputs.count - 1)
                Button("Remove", systemImage: "minus") {
                    if let selection, inputs.indices.contains(selection) { inputs.remove(at: selection) }
                    selection = nil
                }
                .labelStyle(.iconOnly)
                .disabled(selection == nil)
                Spacer()
                Text(totalPages == 1 ? "1 page in all" : "\(totalPages) pages in all")
                    .foregroundStyle(.secondary)
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } else if inputs.count < 2 {
                Text("Add at least one more PDF.").foregroundStyle(.secondary).font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Merge", action: merge)
                    .keyboardShortcut(.defaultAction)
                    .disabled(inputs.count < 2)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func move(by step: Int) {
        guard let selection, inputs.indices.contains(selection + step) else { return }
        inputs.swapAt(selection, selection + step)
        self.selection = selection + step
    }

    private func addFiles() {
        Task {
            let urls = await MacTools.panels.choosePDFs(title: "Merge PDFs", multiple: true)
            guard !urls.isEmpty else { return }
            let loaded = MacTools.loadMergeInputs(urls)
            inputs += loaded.inputs
            errorMessage = loaded.problems.isEmpty ? nil : loaded.problems.joined(separator: "\n")
        }
    }

    private func merge() {
        do {
            try MacTools.merge(inputs)
            close()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
