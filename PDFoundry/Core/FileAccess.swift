import Foundation

// Shared by the iPhone/iPad library (`DocumentStore`, iOS only) and the rest of Core, so Core builds for macOS too.
// Moved here unchanged from `DocumentStore.swift`.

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
}
