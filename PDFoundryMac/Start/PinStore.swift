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

    init(file: URL = URL.applicationSupportDirectory.appending(path: "PinnedFiles.json")) {
        self.file = file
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
            switch Self.resolve(bookmark) {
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
            guard case .found(let pinnedURL, _) = Self.resolve(bookmark) else { return true }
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

    private enum Resolution {
        case found(URL, renewed: Data?)
        case gone
        case unreachable
    }

    private static func bookmark(for url: URL) throws -> Data {
        do {
            return try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            // A file in the app's own container needs no security scope.
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
    }

    private static func resolve(_ bookmark: Data) -> Resolution {
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            do {
                url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                return .gone
            } catch {
                return .unreachable
            }
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return .gone }
        let renewed = stale ? try? bookmarkWithAccess(for: url) : nil
        return .found(url, renewed: renewed)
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
