import Foundation
import Observation

/// Pinned files on the start window. Each pin is an app-scoped security bookmark (the sandbox lets the app reopen
/// the file next time), kept in Application Support `PinnedFiles.json` in the order the files were pinned. A bookmark
/// follows its file when it is moved or renamed; a pin whose file is gone is dropped.
///
/// The iPhone/iPad keys its pins by library file name or open-in-place link (`DocumentStore.pinKey`); the Mac has
/// neither, so it keeps the bookmarks themselves under the same file name.
@MainActor
@Observable
final class PinStore {
    static let shared = PinStore()

    private let file: URL
    /// The bookmarks, in pin order.
    private var bookmarks: [Data]
    /// Files this store started security-scoped access to, so each is started once while the app runs.
    @ObservationIgnored private var accessed: Set<URL> = []

    /// Whether a bookmark's disk is connected; tests answer for an offline disk.
    @ObservationIgnored private let volumeIsMounted: (Data) -> Bool

    init(file: URL = URL.applicationSupportDirectory.appending(path: "PinnedFiles.json"),
         volumeIsMounted: @escaping (Data) -> Bool = PinStore.isVolumeMounted) {
        self.file = file
        self.volumeIsMounted = volumeIsMounted
        bookmarks = (try? JSONDecoder().decode([Data].self, from: Data(contentsOf: file))) ?? []
        refresh()
    }

    /// The pinned files where they are now, in pin order (as of the last `refresh`).
    private(set) var pinned: [URL] = []

    /// Finds the pinned files again: a moved or renamed file is followed (its bookmark renewed), and the pin of a
    /// file that no longer exists is dropped. A file on a disk that isn't connected stays pinned but isn't listed.
    func refresh() {
        var urls: [URL] = []
        var kept: [Data] = []
        var changed = false
        for bookmark in bookmarks {
            switch Self.resolve(bookmark, volumeIsMounted: volumeIsMounted) {
            case .found(let url, let renewed):
                urls.append(url)
                kept.append(renewed ?? bookmark)
                if renewed != nil { changed = true }
            case .gone:
                changed = true
            case .unreachable:
                kept.append(bookmark)
            }
        }
        if changed { save(kept) }
        if urls != pinned { pinned = urls }
    }

    func isPinned(_ url: URL) -> Bool {
        pinned.contains { Self.same($0, url) }
    }

    /// Pins `url` at the end (nothing happens when it is pinned already).
    func pin(_ url: URL) throws {
        refresh()
        guard !isPinned(url) else { return }
        save(bookmarks + [try Self.bookmark(for: url)])
        refresh()
    }

    func unpin(_ url: URL) {
        save(bookmarks.filter { bookmark in
            guard case .found(let pinnedURL, _) = Self.resolve(bookmark, volumeIsMounted: volumeIsMounted) else { return true }
            return !Self.same(pinnedURL, url)
        })
        refresh()
    }

    /// Starts access to a pinned file (security-scoped, from its bookmark) before it is opened or read. Access is
    /// kept while the app runs, so an open document can still save.
    func startAccess(_ url: URL) {
        guard !accessed.contains(url) else { return }
        if url.startAccessingSecurityScopedResource() { accessed.insert(url) }
    }

    // MARK: Bookmarks

    enum Resolution: Equatable {
        case found(URL, renewed: Data?)
        case gone
        case unreachable
    }

    /// Why a file couldn't be pinned.
    enum PinError: LocalizedError {
        case noAccess(String)

        var errorDescription: String? {
            switch self {
            case .noAccess(let name): "“\(name)” couldn't be pinned, because PDFoundry can't keep access to it. Open it with File › Open… first, then pin it."
            }
        }
    }

    /// The app's own folder (its sandbox container): files in it need no security scope.
    nonisolated static let container = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)

    private static func bookmark(for url: URL) throws -> Data {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        return try bookmark(for: url, in: container, scoped: { url in
            try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: [.volumeURLKey], relativeTo: nil)
        }, plain: { url in
            try url.bookmarkData(options: [], includingResourceValuesForKeys: [.volumeURLKey], relativeTo: nil)
        })
    }

    /// A security-scoped bookmark; a plain one only for a file inside `container`. Anything else fails with a
    /// message for the user, never silently with a bookmark that couldn't reopen the file next time.
    static func bookmark(for url: URL, in container: URL, scoped: (URL) throws -> Data, plain: (URL) throws -> Data) throws -> Data {
        do {
            return try scoped(url)
        } catch {
            guard isInside(url, container) else {
                throw PinError.noAccess(url.deletingPathExtension().lastPathComponent)
            }
            return try plain(url)
        }
    }

    static func isInside(_ url: URL, _ folder: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    /// Resolves a bookmark without asking anything and without mounting a disk: this runs on the main thread
    /// whenever the start window comes forward.
    private static let resolving: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]

    private static func resolve(_ bookmark: Data, volumeIsMounted: (Data) -> Bool) -> Resolution {
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: bookmark, options: resolving.union(.withSecurityScope), relativeTo: nil,
                          bookmarkDataIsStale: &stale)
        } catch {
            do {
                url = try URL(resolvingBookmarkData: bookmark, options: resolving, relativeTo: nil, bookmarkDataIsStale: &stale)
            } catch {
                return resolutionAfterFailure(error, volumeIsMounted: volumeIsMounted(bookmark))
            }
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return volumeIsMounted(bookmark) ? .gone : .unreachable
        }
        let renewed = stale ? try? bookmarkWithAccess(for: url) : nil
        return .found(url, renewed: renewed)
    }

    /// What a bookmark that couldn't be resolved means. Only a file that no longer exists on a connected disk is gone
    /// (its pin is dropped). A file on a disk that isn't connected, and any other error (no permission, a damaged
    /// bookmark, a server that doesn't answer), keeps the pin, unlisted, for a later try.
    nonisolated static func resolutionAfterFailure(_ error: any Error, volumeIsMounted: Bool) -> Resolution {
        let error = error as NSError
        let missing = error.domain == NSCocoaErrorDomain
            && (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError)
        return missing && volumeIsMounted ? .gone : .unreachable
    }

    /// Whether the disk a bookmark points to is connected (read from the bookmark itself).
    nonisolated static func isVolumeMounted(_ bookmark: Data) -> Bool {
        let values = URL.resourceValues(forKeys: [.volumeURLKey, .pathKey], fromBookmarkData: bookmark)
        if let volume = values?.volume {
            return FileManager.default.fileExists(atPath: volume.path)
        }
        guard let path = values?.path else { return true }
        let parts = URL(filePath: path).pathComponents
        // "/Volumes/<disk>/…": that disk must be there.
        if parts.count > 2, parts[1] == "Volumes" {
            return FileManager.default.fileExists(atPath: "/Volumes/" + parts[2])
        }
        return true
    }

    /// A new bookmark for a moved file, made while the old one's access is held.
    private static func bookmarkWithAccess(for url: URL) throws -> Data {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        return try bookmark(for: url)
    }

    private static func same(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.resolvingSymlinksInPath().path == b.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func save(_ new: [Data]) {
        bookmarks = new
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(new).write(to: file, options: .atomic)
        } catch {
            // The pins stay in memory for this run.
        }
    }
}
