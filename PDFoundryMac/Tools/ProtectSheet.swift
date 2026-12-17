import AppKit
import SwiftUI

/// Password-protect…: the password twice and the warning, as on iOS. The password stays in this sheet's memory
/// until it is handed to `onProtect`; it is never saved anywhere. On a saved file the Versions warning follows, on
/// top of this sheet.
struct ProtectSheet: View {
    let name: String
    /// Protects the document (the Versions warning goes on this sheet's window); returns an error message, or nil
    /// when it worked or was cancelled.
    let onProtect: (String, NSWindow) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var form = ProtectForm()
    @State private var isWorking = false
    @State private var errorMessage: String?
    /// This sheet's own window, reported as soon as the sheet is in it. Protect waits for it: without it the
    /// warning would be queued behind this sheet on the document window and never show.
    @State private var sheetWindow: NSWindow?
    @FocusState private var focus: Field?

    private enum Field { case password, confirm }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Protect “\(name)” with a Password")
                .font(.headline)
            Form {
                SecureField("Password:", text: $form.password)
                    .focused($focus, equals: .password)
                    .onSubmit { focus = .confirm }
                SecureField("Confirm:", text: $form.confirm)
                    .focused($focus, equals: .confirm)
                    .onSubmit { if canProtect { protect() } }
            }
            VStack(alignment: .leading, spacing: 6) {
                if form.mismatch {
                    Text("The passwords don't match.").foregroundStyle(.red)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
                Label(ProtectForm.warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Protect", action: protect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canProtect)
            }
        }
        .padding(20)
        .frame(width: 420)
        // State is not changed in the middle of a view update: the window is stored on the next turn. Until then
        // Protect is off.
        .background(WindowReader { window in Task { @MainActor in sheetWindow = window } })
        .onAppear { focus = .password }
    }

    private var canProtect: Bool {
        form.canProtect && !isWorking && sheetWindow != nil
    }

    private func protect() {
        guard canProtect, let window = sheetWindow else { return }
        isWorking = true
        let password = form.password
        Task {
            defer { isWorking = false }
            if let error = await onProtect(password, window) {
                errorMessage = error
            } else {
                form = ProtectForm()
                dismiss()
            }
        }
    }
}

/// Hands over the window a SwiftUI view is in, each time it moves into one (and nil when it leaves). Reported from
/// `viewDidMoveToWindow`, so it is known as soon as the view is on screen, not on a later turn of the run loop.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowReportingView {
        let view = WindowReportingView()
        view.onWindow = found
        return view
    }

    func updateNSView(_ view: WindowReportingView, context: Context) {
        view.onWindow = found
    }
}

/// The view behind `WindowReader`.
final class WindowReportingView: NSView {
    var onWindow: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }
}
