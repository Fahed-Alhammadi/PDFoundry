import AppKit

/// Deletes a file's older versions (File › Revert To › Browse All Versions). Apply Redaction and Password-protect
/// use it once the document is saved: versions from before would still hold the content that was blacked out or
/// the file without its password.
nonisolated enum VersionCleaner {
    /// Removes every version of `url` other than the file itself. `presenter` is the open document, so the file
    /// coordinator doesn't ask it to give up the file it is working on.
    nonisolated static func removeOlderVersions(of url: URL, presenter: (any NSFilePresenter)? = nil) throws {
        var coordinationError: NSError?
        var removalError: (any Error)?
        NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: url, options: [], error: &coordinationError) { url in
            do {
                try NSFileVersion.removeOtherVersionsOfItem(at: url)
            } catch {
                removalError = error
            }
        }
        if let error = coordinationError ?? removalError { throw error }
    }
}

/// The question asked before older versions are deleted. Tests answer it themselves.
@MainActor
protocol VersionWarning: AnyObject {
    /// True for Continue, false for Cancel. Shown on `window` when there is one.
    func confirmRemovingVersions(in window: NSWindow?) async -> Bool
}

/// The warning as an alert: a sheet on the document window, or a dialog of its own without one.
@MainActor
final class VersionWarningAlert: VersionWarning {
    static let message = "Older versions of this file will be deleted so the hidden content can't be recovered."

    func confirmRemovingVersions(in window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = Self.message
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        let response = if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
        return response == .alertFirstButtonReturn
    }
}
