import Foundation

// Used by the library (`DocumentStore`) and the rest of Core.

/// Keeps a file from the Files app readable and writable for as long as this object is alive.
nonisolated final class FileAccess: Sendable {
    private let url: URL
    private let granted: Bool

    init(_ url: URL) {
        self.url = url
        granted = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if granted { url.stopAccessingSecurityScopedResource() }
    }

    /// Runs `work` with access to `url`.
    static func with<T>(_ url: URL, _ work: () throws -> T) rethrows -> T {
        let access = FileAccess(url)
        defer { withExtendedLifetime(access) {} }
        return try work()
    }

    /// Reads a file's bytes through a file coordinator (so a file in iCloud is downloaded first), with access to it
    /// if it was picked in Files.
    @concurrent
    static func readCoordinated(_ url: URL) async -> Data? {
        with(url) {
            var data: Data?
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { data = try? Data(contentsOf: $0) }
            return data
        }
    }

    /// Copies a file through a file coordinator in the same way. The copy can be read while the device is locked.
    static func copyCoordinated(_ url: URL, to copy: URL) -> Bool {
        with(url) {
            var isCopied = false
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { source in
                isCopied = (try? FileManager.default.copyItem(at: source, to: copy)) != nil
            }
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: copy.path)
            return isCopied
        }
    }
}
