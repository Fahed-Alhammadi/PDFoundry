import SwiftUI

/// One long piece of work (making a PDF from a scan, merging), shown over the screen with its progress and Cancel.
@Observable
final class Job {
    private(set) var title = ""
    /// Which step is being worked on, and of how many; nil while that isn't known.
    private(set) var step: (number: Int, total: Int)?
    private(set) var isRunning = false
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Runs `work` and tells `failed` what went wrong. Cancelling is not a failure.
    func run(_ title: String, _ work: @escaping (Job) async throws -> Void, failed: @escaping (Error) -> Void) {
        guard !isRunning else { return }
        self.title = title
        step = nil
        isRunning = true
        task = Task {
            // Time to finish when the app leaves the foreground: a scan exists nowhere else until it is written.
            let background = AppBackgroundGuard().begin {}
            defer {
                background.finish()
                isRunning = false
            }
            do {
                try await work(self)
            } catch {
                if !Task.isCancelled { failed(error) }
            }
        }
    }

    func progress(_ done: Int, _ total: Int) {
        step = total > 1 ? (min(done + 1, total), total) : nil
    }

    func cancel() {
        task?.cancel()
    }
}

extension View {
    /// Covers this screen while `job` runs. Quick work shows nothing.
    func jobProgress(_ job: Job) -> some View {
        modifier(JobProgressModifier(job: job))
    }
}

private struct JobProgressModifier: ViewModifier {
    let job: Job

    func body(content: Content) -> some View {
        content.overlay {
            if job.isRunning { JobProgressView(job: job) }
        }
    }
}

private struct JobProgressView: View {
    let job: Job
    @State private var isShown = false

    var body: some View {
        ZStack {
            Color.black.opacity(isShown ? 0.25 : 0.001).ignoresSafeArea()
            if isShown {
                VStack(spacing: 14) {
                    Text(job.title)
                        .font(.headline)
                    if let step = job.step {
                        ProgressView(value: Double(step.number - 1), total: Double(step.total))
                        Text("\(step.number) of \(step.total)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                    Button("Cancel", role: .cancel) { job.cancel() }
                        .frame(minHeight: 44)
                }
                .padding(20)
                .frame(maxWidth: 280)
                .background(.regularMaterial, in: .rect(cornerRadius: 24))
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            isShown = true
        }
    }
}
