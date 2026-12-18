import AppKit
import SwiftUI

/// Make Searchable, on the open document: says how many pages will be read, reads them with progress and Cancel,
/// and says what it found. The text is added as one change (Undo takes it back). Cancel, or closing the document,
/// changes nothing.
struct MakeSearchableSheet: View {
    let document: PDFoundryDocument
    let close: () -> Void

    /// The reading, which runs on the document (closing it cancels the reading too).
    @State private var reading: Task<Int, any Error>?
    @State private var progress: (done: Int, total: Int)?
    @State private var outcome: String?
    @State private var errorMessage: String?

    private var pages: Int { document.model?.pagesNeedingText.count ?? 0 }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "text.viewfinder")
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(headline)
                .font(.headline)
                .multilineTextAlignment(.center)
            if let progress {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                Text("Reading page \(min(progress.done + 1, progress.total)) of \(progress.total)…")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            } else if outcome == nil {
                Text("Text is added over the words, so you can search, select and copy it. The pages look the same.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            HStack {
                Spacer()
                Button(outcome == nil ? "Cancel" : "Done") {
                    reading?.cancel()
                    close()
                }
                .keyboardShortcut(outcome == nil ? .cancelAction : .defaultAction)
                if outcome == nil, progress == nil, pages > 0 {
                    Button("Start", action: start)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 400)
    }

    private var headline: String {
        if let outcome { return outcome }
        switch pages {
        case 0: return "Every page already has text."
        case 1: return "1 page has no text yet and will be read."
        default: return "\(pages) pages have no text yet and will be read."
        }
    }

    private func start() {
        progress = (0, pages)
        errorMessage = nil
        guard let running = MacTools.makeSearchable(in: document, progress: { done, total in progress = (done, total) }) else {
            progress = nil
            return
        }
        reading = running
        Task {
            do {
                let count = try await running.value
                progress = nil
                outcome = count == 0 ? OCR.nothingFoundMessage
                    : (count == 1 ? "Text was added to 1 page." : "Text was added to \(count) pages.")
            } catch is CancellationError {
                progress = nil
            } catch {
                progress = nil
                errorMessage = error.localizedDescription
            }
            reading = nil
        }
    }
}
