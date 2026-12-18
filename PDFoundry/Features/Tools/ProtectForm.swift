import Foundation

/// What the Protect sheet asks for: the same password twice.
struct ProtectForm {
    var password = ""
    var confirm = ""

    static let warning = "If you forget the password, the file can't be opened, and it can't be recovered."

    var canProtect: Bool { !password.isEmpty && password == confirm }
    /// Shown once both fields have something in them but don't match.
    var mismatch: Bool { !password.isEmpty && !confirm.isEmpty && password != confirm }
}
