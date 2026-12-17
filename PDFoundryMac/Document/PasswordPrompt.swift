import AppKit

/// Asks for the password of a protected PDF while it is being opened. Returns nil when the user cancels.
/// A protocol so tests can answer for the user.
@MainActor
protocol PasswordAsking: AnyObject {
    /// `name`: the file's name. `wrong`: the last password didn't open it, so say so.
    func ask(for name: String, wrong: Bool) -> String?
}

/// The real question: a small modal panel, shown before the document's window exists (NSDocument reads the file
/// before it makes the window, so there is nothing to attach a sheet to yet). The password stays in memory only.
@MainActor
final class PasswordPrompt: PasswordAsking {
    func ask(for name: String, wrong: Bool) -> String? {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "“\(name)” is password protected."
        alert.informativeText = wrong ? "Wrong password. Try again." : "Enter the password to open it."
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Password"
        field.setAccessibilityLabel("Password")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
}
