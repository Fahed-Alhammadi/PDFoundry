import Observation
import PDFKit
import UIKit

/// One PDF shown in the library: a document kept in PDFoundry, or a file opened where it lives.
nonisolated struct PDFItem: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let pageCount: Int
    let size: Int64
    let modified: Date
    let isLocked: Bool
    /// Where the file lives when it is not in PDFoundry's own folder, for example "iCloud Drive › Contracts".
    /// Nil for documents kept in PDFoundry.
    var location: String?
    /// The folder inside PDFoundry's own folder the document is in ("Invoices/2026"); nil at the top.
    var folder: String?
    /// The file is in iCloud and not on this device yet. It downloads when it is opened.
    var needsDownload = false
    /// For a file opened in place: the id of its saved link, which stays the same when the file is moved or renamed.
    var linkID: String?

    var id: URL { url }

    /// Picked in the Files app for one job on the Tools tab: not opened here, not listed, never deleted or forgotten.
    var isPicked = false

    /// Opened in place from the Files app, not copied into PDFoundry.
    var isExternal: Bool { location != nil }

    /// Where the file is, when that isn't simply PDFoundry.
    var place: String? {
        location ?? folder.map { DocumentStore.place(inFolder: $0) }
    }

    var detail: String {
        if needsDownload { return "In iCloud" }
        let pages = isLocked ? "Locked" : (pageCount == 1 ? "1 page" : "\(pageCount) pages")
        return "\(pages) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case recent, name, size

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: "Date Modified"
        case .name: "Name"
        case .size: "Size"
        }
    }
}

/// A file handed to the app that could not be opened: its name and what went wrong.
struct OpenFailure: Equatable {
    let name: String
    let reason: String
}

/// The library: every PDF in the app's Documents folder and the folders in it (also visible in the Files app), plus files that were
/// opened where they live (iCloud Drive, another folder) and are edited in place without being copied.
@Observable
final class DocumentStore {
    private(set) var items: [PDFItem] = []
    private(set) var isLoaded = false
    /// A document opened from outside the app, waiting to be shown by the library.
    var pendingOpen: URL?
    /// A file handed over by another app that could not be opened, for the library to explain.
    var openFailure: OpenFailure?
    /// The tool to open on top of `pendingOpen` (Page Numbers, Watermark, Make Searchable, Redact from Tools).
    @ObservationIgnored private var pendingTool: (url: URL, tool: ReaderTool)?

    // MARK: The document on screen

    /// The Documents tab's navigation: the document open in the reader, or nothing.
    var path: [URL] = []
    /// Goes up when the open document is replaced by a new reader of the same file, which `path` can't say.
    private(set) var visit = 0
    /// A document waiting for the open one to be closed, which has something to ask first.
    @ObservationIgnored private(set) var waitingOpen: URL?

    /// Shows a document. If another one is open with redaction boxes waiting or edits that aren't in its file, it asks
    /// about them first, and this one opens after the answer.
    func show(_ url: URL) {
        if let open = path.last {
            let reader = readers.last { $0.openedURL == open }
            // After Save a Copy the reader shows the copy, not the file it was opened for.
            guard (reader?.url ?? open).standardizedFileURL != url.standardizedFileURL else { return }
            if let reader {
                reader.finishMode()
                if reader.mustAskBeforeLeaving {
                    waitingOpen = url
                    reader.wantsToLeave = true
                    return
                }
            }
        }
        present(url)
    }

    private func present(_ url: URL) {
        guard let open = path.last, open.standardizedFileURL == url.standardizedFileURL else {
            path = [url]
            return
        }
        readers.last { $0.openedURL == open }?.followFile()
        visit += 1
    }

    /// Opens the waiting document, if there is one.
    func openWaiting() -> Bool {
        guard let next = waitingOpen else { return false }
        waitingOpen = nil
        present(next)
        return true
    }

    /// The open document stays: nothing waits for it any more.
    func stay() {
        waitingOpen = nil
        pendingTool = nil
    }

    /// Shows the document in the reader with `tool` on top.
    func open(_ url: URL, with tool: ReaderTool) {
        pendingTool = (url.standardizedFileURL, tool)
        pendingOpen = url
    }

    /// The tool waiting for the reader of `url`, handed over once.
    func takeReaderTool(for url: URL) -> ReaderTool? {
        guard let pending = pendingTool, pending.url == url.standardizedFileURL else { return nil }
        pendingTool = nil
        return pending.tool
    }

    let directory: URL
    /// Remembers the files opened in place, as bookmarks that keep working after a restart.
    private let linksFile: URL
    /// Files under these folders are temporary hand-overs from other apps (Mail, Safari, the share sheet).
    /// They have no lasting home, so they are copied into the library instead of being opened in place.
    private let copyRoots: [URL]

    /// The pinned files, in the order they were pinned (see `pinKey`).
    private let pinsFile: URL

    /// The page each document was last read on (see `lastPage`).
    private let pagesFile: URL

    init(directory: URL = URL.documentsDirectory, linksFile: URL? = nil, copyRoots: [URL]? = nil, pinsFile: URL? = nil) {
        self.directory = directory
        self.linksFile = linksFile ?? URL.applicationSupportDirectory.appending(path: "OpenedFiles.json")
        self.copyRoots = copyRoots ?? [URL(filePath: NSHomeDirectory())]
        self.pinsFile = pinsFile ?? URL.applicationSupportDirectory.appending(path: "PinnedFiles.json")
        pagesFile = self.pinsFile.deletingLastPathComponent().appending(path: "LastPages.json")
        lastPages = (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: pagesFile))) ?? [:]
        pinned = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: self.pinsFile))) ?? []
    }

    func start() async {
        TemporaryFiles.sweep()
        seedWelcomeGuideIfNeeded()
        await refresh()
    }

    /// Counts the refreshes, so one that started earlier never replaces the list of one that started later.
    @ObservationIgnored private var refreshCount = 0

    func refresh() async {
        refreshCount += 1
        let turn = refreshCount
        let kept = await Self.scan(directory)
        let (linked, dead, renewed) = await Self.resolve(links, device: Self.device)
        // Files that were deleted drop off the list. Only those exact bookmarks are removed: another file may
        // have been opened while this was working, and it must not be lost. A file that just can't be reached
        // right now (its app is signed out, a drive is unplugged) keeps its bookmark and comes back later.
        if !dead.isEmpty || !renewed.isEmpty {
            links = links.filter { !dead.contains($0.bookmark) }.map { link in
                renewed[link.bookmark].map { Link(id: link.id, bookmark: $0, added: link.added) } ?? link
            }
        }
        // A later refresh has started and has newer facts: the list is left to it.
        guard turn == refreshCount else { return }
        let own = Set(kept.map { $0.url.standardizedFileURL })
        items = kept + linked.filter { !own.contains($0.url.standardizedFileURL) }
        isLoaded = true
        prunePins()
    }

    // MARK: Pins

    /// Pinned files, in the order they were pinned. Kept by identity: a document in PDFoundry by its place
    /// and name, a file opened in place by its link (so it stays pinned when moved or renamed). Pinning never copies or
    /// moves a file.
    private(set) var pinned: [String] = []

    func pinKey(_ item: PDFItem) -> String {
        if let link = item.linkID { return "link:" + link }
        return item.isExternal ? "file:" + item.url.standardizedFileURL.path : libraryKey(item.url)
    }

    private func libraryKey(_ url: URL) -> String {
        let folders = Self.folders(of: url, in: directory) ?? []
        return "library:" + (folders + [url.lastPathComponent]).joined(separator: "/")
    }

    func isPinned(_ item: PDFItem) -> Bool { pinned.contains(pinKey(item)) }

    func pin(_ item: PDFItem) {
        guard !isPinned(item) else { return }
        setPins(pinned + [pinKey(item)])
    }

    func unpin(_ item: PDFItem) {
        setPins(pinned.filter { $0 != pinKey(item) })
    }

    /// The pinned ones among `list`, in pin order.
    func pinnedItems(in list: [PDFItem]) -> [PDFItem] {
        let byKey = Dictionary(list.map { (pinKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        return pinned.compactMap { byKey[$0] }
    }

    /// The rest of `list`, in its own order.
    func unpinnedItems(in list: [PDFItem]) -> [PDFItem] {
        let keys = Set(pinned)
        return list.filter { !keys.contains(pinKey($0)) }
    }

    private func setPins(_ keys: [String]) {
        guard keys != pinned else { return }
        pinned = keys
        try? FileManager.default.createDirectory(at: pinsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(keys).write(to: pinsFile, options: .atomic)
    }

    /// Drops pins whose file is gone: a document no longer in PDFoundry, or a link that was removed (the file was
    /// deleted or taken off the list). A file opened in place that just can't be reached right now keeps its pin,
    /// as it keeps its link.
    private func prunePins() {
        let present = Set(items.map(pinKey))
        let linked = Set(links.map { "link:" + $0.id })
        setPins(pinned.filter { present.contains($0) || linked.contains($0) })
        setLastPages(lastPages.filter { present.contains($0.key) || linked.contains($0.key) })
    }

    // MARK: Last page

    /// The page (from 0) each document was last read on, by the same identity as pins. Nothing else is kept, and only here
    /// on the device. The first page is not kept: documents open on it anyway.
    @ObservationIgnored private var lastPages: [String: Int]

    func lastPage(of url: URL) -> Int { pageKey(url).flatMap { lastPages[$0] } ?? 0 }

    func setLastPage(_ index: Int, of url: URL) {
        guard let key = pageKey(url) else { return }
        var pages = lastPages
        pages[key] = index > 0 ? index : nil
        setLastPages(pages)
    }

    /// Nil for a file that isn't on the list.
    private func pageKey(_ url: URL) -> String? {
        let file = url.standardizedFileURL
        return items.first { $0.url.standardizedFileURL == file }.map(pinKey) ?? (isInLibrary(url) ? libraryKey(url) : nil)
    }

    private func setLastPages(_ pages: [String: Int]) {
        guard pages != lastPages else { return }
        lastPages = pages
        try? FileManager.default.createDirectory(at: pagesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(pages).write(to: pagesFile, options: .atomic)
    }

    // MARK: Files opened in place

    fileprivate struct Link: Codable, Sendable {
        /// Stays the same for as long as the file is on the list (pins refer to it).
        var id: String
        var bookmark: Data
        var added: Date

        init(id: String = UUID().uuidString, bookmark: Data, added: Date) {
            self.id = id
            self.bookmark = bookmark
            self.added = added
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Links saved before ids existed get one when read (and keep it once the list is saved again).
            id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
            bookmark = try container.decode(Data.self, forKey: .bookmark)
            added = try container.decode(Date.self, forKey: .added)
        }
    }

    private var links: [Link] {
        get {
            guard let data = try? Data(contentsOf: linksFile),
                  let decoded = try? JSONDecoder().decode([Link].self, from: data) else { return [] }
            // Saved before links had ids: the ids just given out are saved, so they stay the same from now on.
            struct Stored: Decodable { var id: String? }
            if let stored = try? JSONDecoder().decode([Stored].self, from: data), stored.contains(where: { $0.id == nil }) {
                try? JSONEncoder().encode(decoded).write(to: linksFile, options: .atomic)
            }
            return decoded
        }
        set {
            try? FileManager.default.createDirectory(at: linksFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(newValue).write(to: linksFile, options: .atomic)
        }
    }

    /// The folders between PDFoundry's own folder and the file; nil when it isn't in there. Hidden folders (what the
    /// Files app deleted) and Inbox (where iOS puts hand-overs) don't count as PDFoundry's.
    private nonisolated static func folders(of url: URL, in directory: URL) -> [String]? {
        let root = directory.standardizedFileURL.path + "/"
        let path = url.deletingLastPathComponent().standardizedFileURL.path + "/"
        guard path.hasPrefix(root) else { return nil }
        let parts = path.dropFirst(root.count).split(separator: "/").map(String.init)
        return parts.first == "Inbox" || parts.contains { $0.hasPrefix(".") } ? nil : parts
    }

    /// "PDFoundry › Invoices › 2026"
    nonisolated static func place(inFolder folder: String) -> String {
        (["PDFoundry"] + folder.split(separator: "/").map(String.init)).joined(separator: " › ")
    }

    /// Where a file is, for people to read.
    static func place(of url: URL, library: URL = .documentsDirectory) -> String {
        folders(of: url, in: library).map { place(inFolder: $0.joined(separator: "/")) } ?? location(of: url)
    }

    /// Every PDF in the library, also in folders made in the Files app.
    private nonisolated static func libraryFiles(in directory: URL, keys: [URLResourceKey]) -> [URL] {
        let found = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        return (found?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension.lowercased() == "pdf" && folders(of: $0, in: directory) != nil }
    }

    /// Is this a temporary hand-over that must be copied, not a file with a lasting home?
    private func mustCopy(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return copyRoots.contains { path.hasPrefix($0.standardizedFileURL.path + "/") }
    }

    private func isInLibrary(_ url: URL) -> Bool {
        Self.folders(of: url, in: directory) != nil
    }

    /// Opens files from the Files app. A file with a lasting home is opened where it is and listed with its
    /// location; nothing is copied. Temporary hand-overs are copied into the library. Returns where each file is.
    @discardableResult
    func open(_ urls: [URL]) async throws -> [URL] {
        var opened: [URL] = []
        let known = Set(await Self.resolve(links, device: Self.device).0.map { $0.url.standardizedFileURL })
        var added: [Link] = []
        for url in urls {
            if isInLibrary(url) {
                opened.append(url)
            } else if mustCopy(url) {
                opened += try await importFiles([url])
            } else {
                try FileAccess.with(url) {
                    guard Self.isPDF(url) else { throw PDFoundryError.unreadable(url.deletingPathExtension().lastPathComponent) }
                    if !known.contains(url.standardizedFileURL) {
                        added.append(Link(bookmark: try url.bookmarkData(), added: .now))
                    }
                }
                opened.append(url)
            }
        }
        if !added.isEmpty { links += added } // read again here, so nothing saved meanwhile is overwritten
        await refresh()
        return opened
    }

    /// Takes files opened in place off the list. The files themselves are not touched.
    func forget(_ targets: [PDFItem]) async {
        let gone = Set(targets.filter(\.isExternal).map { $0.url.standardizedFileURL })
        guard !gone.isEmpty else { return }
        links = links.filter { link in
            var stale = false
            // A bookmark that can't be read right now is kept: refresh removes the ones that are really dead.
            guard let url = try? URL(resolvingBookmarkData: link.bookmark, bookmarkDataIsStale: &stale) else { return true }
            return !gone.contains(url.standardizedFileURL)
        }
        await refresh()
    }

    /// Copies a file opened in place into PDFoundry's own folder.
    @discardableResult
    func saveCopy(of item: PDFItem) async throws -> URL {
        let destination = uniqueURL(named: item.name)
        try FileAccess.with(item.url) { try FileManager.default.copyItem(at: item.url, to: destination) }
        await refresh()
        return destination
    }

    /// The file to hand to the share sheet: the document itself, or a temporary copy of a file opened in place.
    func shareableFile(for item: PDFItem) async throws -> URL {
        guard item.isExternal else { return item.url }
        guard let data = await Self.readCoordinated(item.url) else { throw PDFoundryError.unreadable(item.name) }
        return try TemporaryFiles.share(data, named: item.name)
    }

    /// Describes a file picked in the Files app for a single job (a tool), without opening it here or adding it
    /// to the list. It is read through a file coordinator, so a file still in iCloud is downloaded first and its
    /// page count is right. It carries its location and `isPicked`, so it is never deleted or taken off the list.
    nonisolated static func pickedItem(_ url: URL) async -> PDFItem? {
        guard let data = await readCoordinated(url), data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil else { return nil }
        let document = PDFDocument(data: data)
        guard let document else { return nil }
        let modified = FileAccess.with(url) { try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        let device = await Self.device
        return PDFItem(
            url: url,
            name: url.deletingPathExtension().lastPathComponent,
            pageCount: document.pageCount,
            size: Int64(data.count),
            modified: modified ?? .now,
            isLocked: document.isLocked,
            location: location(of: url, device: device),
            isPicked: true
        )
    }

    private nonisolated static func isPDF(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return url.pathExtension.lowercased() == "pdf" }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 1024)) ?? Data()
        // A file still in iCloud has no bytes here yet: trust its name.
        return head.isEmpty ? url.pathExtension.lowercased() == "pdf" : head.range(of: Data("%PDF-".utf8)) != nil
    }

    /// "iPad" or "iPhone". UIDevice can only be asked on the main actor.
    private static var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    static func location(of url: URL) -> String { location(of: url, device: device) }

    /// A short, readable place name for a file outside PDFoundry: "iCloud Drive › Contracts".
    private nonisolated static func location(of url: URL, device: String) -> String {
        let folder = url.deletingLastPathComponent()
        let parts = folder.pathComponents
        var root = "Files"
        var rest: [String] = []
        if let index = parts.firstIndex(where: { $0.hasPrefix("com~apple~CloudDocs") }) {
            root = "iCloud Drive"
            rest = Array(parts[(index + 1)...])
        } else if let index = parts.firstIndex(of: "Mobile Documents") {
            root = "iCloud Drive"
            rest = Array(parts[(index + 1)...]).filter { $0 != "Documents" && !$0.contains("~") }
        } else if let index = parts.firstIndex(of: "File Provider Storage") {
            root = "On My \(device)"
            rest = Array(parts[(index + 1)...])
        } else if let last = parts.last, last != "/" {
            rest = [last]
        }
        guard let last = rest.last else { return root }
        return "\(root) › \(last)"
    }

    func sorted(_ sort: LibrarySort, matching query: String) -> [PDFItem] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let filtered = trimmed.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        switch sort {
        case .recent: return filtered.sorted { $0.modified > $1.modified }
        case .name: return filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size: return filtered.sorted { $0.size > $1.size }
        }
    }

    // MARK: Adding

    /// Brings files into the library and returns where each one is.
    /// A file whose contents are already in the library is not copied again: its existing document is returned.
    @discardableResult
    func importFiles(_ urls: [URL]) async throws -> [URL] {
        var imported: [URL] = []
        for url in urls {
            if isInLibrary(url) {
                imported.append(url)
                continue
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let existing = existingCopy(of: url) {
                if !imported.contains(existing) { imported.append(existing) }
                continue
            }
            let destination = uniqueURL(named: url.deletingPathExtension().lastPathComponent)
            try FileManager.default.copyItem(at: url, to: destination)
            imported.append(destination)
        }
        await refresh()
        return imported
    }

    /// A document already in the library with exactly the same contents as `url`, if there is one.
    /// Files handed over by other apps arrive as temporary copies, so contents are the only thing to compare.
    func existingCopy(of url: URL) -> URL? {
        let manager = FileManager.default
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        return Self.libraryFiles(in: directory, keys: [.fileSizeKey]).first { candidate in
            (try? candidate.resourceValues(forKeys: [.fileSizeKey]))?.fileSize == size
                && manager.contentsEqual(atPath: candidate.path, andPath: url.path)
        }
    }

    /// Handles a PDF handed to the app by Files, Mail, Safari or the share sheet.
    func openExternal(_ url: URL) {
        Task { await receive(url) }
    }

    /// Opens a PDF handed over by another app. When that fails (the other app denied access, the file is not a PDF),
    /// `openFailure` says which file and why, instead of nothing happening.
    func receive(_ url: URL) async {
        let name = url.deletingPathExtension().lastPathComponent
        do {
            if let first = try await open([url]).first {
                openFailure = nil
                pendingOpen = first
            } else {
                openFailure = OpenFailure(name: name, reason: PDFoundryError.unreadable(name).localizedDescription)
            }
        } catch {
            openFailure = OpenFailure(name: name, reason: error.localizedDescription)
        }
    }

    /// Writes `document` as a new file in the library. With a password, the file is encrypted with it.
    @discardableResult
    func save(_ document: PDFDocument, named name: String, password: String? = nil, refreshing: Bool = true) async throws -> URL {
        let destination = uniqueURL(named: name)
        guard let data = PDFOperations.data(of: document, password: password),
              (try? data.write(to: destination, options: .atomic)) != nil else { throw PDFoundryError.writeFailed }
        if refreshing { await refresh() }
        return destination
    }

    /// Keeps a compressed copy in the library as "<name> (compressed)". The source is not touched or listed.
    func saveCompressed(_ data: Data, named name: String) async throws -> PDFItem {
        let destination = uniqueURL(named: name + " (compressed)")
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            throw PDFoundryError.writeFailed
        }
        let document = PDFDocument(data: data)
        await refresh()
        return item(for: destination, pageCount: document?.pageCount ?? 0, isLocked: document?.isLocked ?? false)
    }

    /// Keeps bytes saved from an interrupted save as "<name> (recovered)" in the library, when the file they came
    /// from can't be found any more.
    @discardableResult
    func saveRecovered(_ data: Data, named name: String) async throws -> URL {
        let destination = uniqueURL(named: name + " (recovered)")
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            throw PDFoundryError.writeFailed
        }
        await refresh()
        return destination
    }

    /// The listed item for a file just written to the library.
    private func item(for url: URL, pageCount: Int, isLocked: Bool) -> PDFItem {
        items.first { $0.url.standardizedFileURL == url.standardizedFileURL } ?? PDFItem(
            url: url,
            name: url.deletingPathExtension().lastPathComponent,
            pageCount: pageCount,
            size: 0,
            modified: .now,
            isLocked: isLocked
        )
    }

    /// Splits the file at `url` into new documents in the library, one per entry of `parts` (zero-based page
    /// lists), named "<name> (part 1)", "(part 2)"… Like Extract, the source is only read, never written or listed.
    /// A protected source needs its password (with full access), and every part is protected with it too.
    /// The work is done away from the main thread. If a part can't be made, or the task is
    /// cancelled, the parts already written are removed.
    func split(_ url: URL, into parts: [[Int]], password: String?) async throws -> [PDFItem] {
        let name = url.deletingPathExtension().lastPathComponent
        let destinations = uniqueURLs(named: parts.indices.map { FileNaming.splitPart(of: name, index: $0) })
        let data = await Self.readCoordinated(url)
        do {
            let result = try await Self.writeParts(of: data, named: name, password: password, parts: parts, to: destinations)
            await refresh()
            return zip(destinations, result.pageCounts).map { item(for: $0, pageCount: $1, isLocked: result.isProtected) }
        } catch {
            await refresh()
            throw error
        }
    }

    /// Free names for several new documents at once (none of them written yet).
    private func uniqueURLs(named names: [String]) -> [URL] {
        var taken: Set<String> = []
        return names.map { name in
            var url = uniqueURL(named: name)
            var counter = 2
            while taken.contains(url.lastPathComponent) {
                url = uniqueURL(named: "\(name) \(counter)")
                counter += 1
            }
            taken.insert(url.lastPathComponent)
            return url
        }
    }

    /// Reads a source with full access and writes one new document per page list, keeping the source's password.
    /// Runs away from the main thread; every PDFDocument here is made and used on this one task.
    @concurrent
    private nonisolated static func writeParts(of data: Data?, named name: String, password: String?, parts: [[Int]],
                                               to destinations: [URL]) async throws -> (pageCounts: [Int], isProtected: Bool) {
        let source = try PDFOperations.fullAccess(data, password: password, name: name)
        let keep = source.isEncrypted ? password : nil
        var written: [URL] = []
        var counts: [Int] = []
        do {
            for (pages, destination) in zip(parts, destinations) {
                try Task.checkCancellation()
                let document = try PDFOperations.extract(pages, from: source)
                guard document.write(to: destination, withOptions: PDFOperations.writeOptions(password: keep)) else {
                    try? FileManager.default.removeItem(at: destination)
                    throw PDFoundryError.writeFailed
                }
                written.append(destination)
                counts.append(document.pageCount)
            }
            try Task.checkCancellation()
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        return (counts, keep != nil)
    }

    /// Puts a document made in a temporary file into the library.
    func take(_ file: URL, named name: String) async throws -> URL {
        let destination = uniqueURL(named: name)
        do {
            try FileManager.default.moveItem(at: file, to: destination)
        } catch {
            throw PDFoundryError.writeFailed
        }
        await refresh()
        return destination
    }

    @discardableResult
    func merge(_ sources: [PDFItem], named name: String, deleteOriginals: Bool,
               progress: @escaping @MainActor @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> URL {
        let file = try TemporaryFiles.newFile()
        defer { TemporaryFiles.remove(file) }
        try await Self.writeMerged(sources.map { ($0.name, $0.url) }, to: file, progress: progress)
        let destination = try await take(file, named: name)
        if deleteOriginals {
            // Only documents kept in PDFoundry are deleted. Files opened in place are just taken off the list.
            // Files picked in Files for this merge are left alone, even when the same file is also on the list.
            let kept = sources.filter { !$0.isPicked }
            for source in kept where !source.isExternal { try? FileManager.default.removeItem(at: source.url) }
            await forget(kept)
            await refresh()
        }
        return destination
    }

    /// Copies the sources through a file coordinator (so files in iCloud are downloaded first) to beside `file`, joins them
    /// and writes the result, all away from the main thread. The copies are read from the disk as their pages are needed, so
    /// large sources are not all in memory at once. The file is read back: it must have every page, because the originals
    /// may be deleted next.
    @concurrent
    private nonisolated static func writeMerged(_ sources: [(name: String, url: URL)], to file: URL,
                                                progress: @MainActor @Sendable (Int, Int) -> Void) async throws {
        var contents: [(name: String, data: Data?)] = []
        for (step, source) in sources.enumerated() {
            try Task.checkCancellation()
            await progress(step, sources.count)
            let copy = file.deletingLastPathComponent().appending(path: "Source \(step).pdf")
            contents.append((source.name, FileAccess.copyCoordinated(source.url, to: copy) ? try? Data(contentsOf: copy, options: .alwaysMapped) : nil))
        }
        let merged = try PDFOperations.merge(contents)
        guard merged.write(to: file), PDFDocument(url: file)?.pageCount == merged.pageCount else { throw PDFoundryError.writeFailed }
        try Task.checkCancellation()
    }

    /// Copies the pages at `pages` (zero-based, kept in document order) of the file at `url` into a new document in
    /// the library, named "<name> (pages)". The source is only read, never written: it may be a file opened in
    /// place, whose every change would otherwise land in the real file. It is not added to the library either.
    /// A protected source needs its password (with full access), and the new document keeps it.
    func extractPages(from url: URL, pages: IndexSet, password: String? = nil) async throws -> PDFItem {
        let name = url.deletingPathExtension().lastPathComponent
        let destination = uniqueURL(named: name + " (pages)")
        let data = await Self.readCoordinated(url)
        let result = try await Self.writeParts(of: data, named: name, password: password, parts: [Array(pages)], to: [destination])
        await refresh()
        return item(for: destination, pageCount: result.pageCounts[0], isLocked: result.isProtected)
    }

    /// Reads a file's bytes through a file coordinator (so a file in iCloud is downloaded first), with access to it
    /// if it was picked in Files.
    @concurrent
    nonisolated static func readCoordinated(_ url: URL) async -> Data? {
        await FileAccess.readCoordinated(url)
    }

    // MARK: Changing

    // MARK: Open readers

    /// The readers whose edits may not all be saved yet: the one on screen, and closed ones until their last save is done.
    @ObservationIgnored private var readers: [ReaderModel] = []
    /// A closed reader whose edits couldn't be saved, until it is shown again.
    private(set) var unsavedReader: ReaderModel?
    /// The app says so.
    var showUnsaved = false

    /// The reader showing a file tells the store, so a tool that changes the file (Protect) can tell it back.
    func attach(_ reader: ReaderModel) {
        keep(reader)
        if unsavedReader === reader {
            unsavedReader = nil
            showUnsaved = false
        }
    }

    /// A reader that is closing: it may have one more edit to save (a field that was still being typed in).
    func keep(_ reader: ReaderModel) {
        if !readers.contains(where: { $0 === reader }) { readers.append(reader) }
    }

    private func openReader(for url: URL) -> ReaderModel? {
        let target = url.standardizedFileURL
        return readers.last { $0.url.standardizedFileURL == target }
    }

    /// The closed reader of `url` that still holds unsaved edits: it is shown again instead of reading the file anew.
    func keptReader(for url: URL) -> ReaderModel? {
        readers.last { $0.openedURL == url && $0.hasUnsavedEdits }
    }

    /// Lets go of the readers that are closed, once their edits are in their files. If they couldn't be written,
    /// the reader is kept with them and `unsavedReader` says so. Refreshes the list before and after.
    func settleReaders() async {
        let closed = readers.filter { !path.contains($0.openedURL) }
        for reader in closed { reader.followFile() }
        if closed.contains(where: \.hasUnsavedEdits) { await refresh() }
        for reader in closed {
            reader.flushSaves()
            await reader.saved()
            guard !path.contains(reader.openedURL) else { continue }
            if !reader.hasUnsavedEdits {
                readers.removeAll { $0 === reader }
            } else if reader.saveProblem != nil, unsavedReader == nil || unsavedReader === reader {
                reader.showSaveProblem = false
                unsavedReader = reader
                showUnsaved = true
            }
        }
        await refresh()
    }

    /// Protects the file at `url` with `password`, in place: the file itself is overwritten with the encrypted
    /// version (a file opened in place stays where it is; nothing is copied). An already protected file is refused.
    /// If the file is open in a reader, the reader writes its own document with the password, through the same
    /// check for outside changes as every save; a version changed elsewhere is then left alone (and the reader asks
    /// what to keep). Otherwise the file on disk is encrypted, with a recovery copy while it is overwritten.
    func protect(_ url: URL, password: String) async throws {
        let name = url.deletingPathExtension().lastPathComponent
        guard !password.isEmpty else { throw PDFoundryError.wrongPassword }
        if let reader = openReader(for: url), reader.document != nil, !reader.isLocked {
            reader.syncFields()
            try reader.protectFromTools(password: password)
        } else {
            let atomic = isInLibrary(url)
            try await Self.protectFile(at: url, named: name, password: password, atomic: atomic, recovery: atomic ? nil : .shared)
        }
        await refresh()
    }

    /// The file is compared, inside the coordinated write, with what was read here: a version another app or device wrote in
    /// between is left alone. `read` is replaced in tests.
    @concurrent
    nonisolated static func protectFile(at url: URL, named name: String, password: String, atomic: Bool, recovery: Recovery?,
                                        read: @Sendable (URL) async -> Data? = readCoordinated) async throws {
        guard let data = await read(url), let document = PDFDocument(data: data) else {
            throw PDFoundryError.unreadable(name)
        }
        guard !document.isEncrypted else { throw PDFoundryError.alreadyProtected(name) }
        // Without a stamp: the bytes decide, whatever date the file had when it was read.
        let baseline = FileBaseline(data: data, stamp: nil)
        let failure: PDFoundryError? = FileAccess.with(url) {
            var failure: PDFoundryError? = .writeFailed
            var error: NSError?
            // Coordinated, as the reader's saves are, so iCloud Drive and other apps see one complete change.
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { target in
                switch FileCheck.check(target, against: baseline) {
                case .changed: failure = .changedElsewhere(name)
                case .missing: failure = .unreadable(name)
                case .unchanged:
                    if PDFOperations.writeInPlace(document, to: target, password: password, atomic: atomic, recovery: recovery) { failure = nil }
                }
            }
            return failure
        }
        if let failure { throw failure }
    }

    func rename(_ item: PDFItem, to newName: String) async throws {
        let clean = Self.sanitized(newName)
        guard !clean.isEmpty, clean != item.name else { return }
        let destination = uniqueURL(named: clean, in: item.url.deletingLastPathComponent())
        try FileManager.default.moveItem(at: item.url, to: destination)
        // A pinned document stays pinned, in the same place.
        let old = pinKey(item)
        setPins(pinned.map { $0 == old ? libraryKey(destination) : $0 })
        if let page = lastPages[old] { setLastPages(lastPages.merging([libraryKey(destination): page]) { $1 }) }
        await refresh()
    }

    func duplicate(_ item: PDFItem) async throws {
        try FileManager.default.copyItem(at: item.url, to: uniqueURL(named: item.name + " copy", in: item.url.deletingLastPathComponent()))
        await refresh()
    }

    /// Deletes documents kept in PDFoundry. Files opened in place are only taken off the list.
    func delete(_ targets: [PDFItem]) async {
        for item in targets where !item.isExternal { try? FileManager.default.removeItem(at: item.url) }
        await forget(targets)
        await refresh()
    }

    // MARK: Helpers

    /// A free name in the library, or in one of its folders.
    func uniqueURL(named rawName: String, in folder: URL? = nil) -> URL {
        let base = Self.sanitized(rawName).isEmpty ? "Untitled" : Self.sanitized(rawName)
        return FileNaming.freeURL(base: base, extension: "pdf", in: folder ?? directory)
    }

    static func sanitized(_ name: String) -> String {
        var clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.lowercased().hasSuffix(".pdf") { clean = String(clean.dropLast(4)) }
        while clean.hasPrefix(".") { clean.removeFirst() }
        return String(clean.prefix(120))
    }

    private func seedWelcomeGuideIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: SettingsKey.didSeedWelcome) else { return }
        do {
            try WelcomeGuide.data().write(to: uniqueURL(named: "Welcome to PDFoundry"), options: .atomic)
            defaults.set(true, forKey: SettingsKey.didSeedWelcome)
        } catch {
            // Not marked as done (the disk may be full): it is tried again at the next launch.
        }
    }

    @concurrent
    private nonisolated static func scan(_ directory: URL) async -> [PDFItem] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        return libraryFiles(in: directory, keys: keys).map { url in
            let folders = folders(of: url, in: directory) ?? []
            let values = try? url.resourceValues(forKeys: Set(keys))
            let document = PDFDocument(url: url)
            return PDFItem(
                url: url,
                name: url.deletingPathExtension().lastPathComponent,
                pageCount: document?.pageCount ?? 0,
                size: Int64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate ?? .distantPast,
                isLocked: document?.isLocked ?? false,
                folder: folders.isEmpty ? nil : folders.joined(separator: "/")
            )
        }
    }
}

extension DocumentStore {
    /// The file is certainly gone (deleted), not just out of reach for now.
    private nonisolated static func isGone(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == NSCocoaErrorDomain else { return false }
        return error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError
    }

    /// Turns the saved bookmarks back into files. Returns the items to show, the bookmarks whose file is gone
    /// (deleted) so they can be dropped, and fresh bookmarks for the ones the system reported as stale.
    /// A file that can't be reached right now is left out of the items but keeps its bookmark.
    @concurrent
    fileprivate nonisolated static func resolve(_ links: [Link], device: String) async -> ([PDFItem], Set<Data>, [Data: Data]) {
        var items: [PDFItem] = []
        var dead: Set<Data> = []
        var renewed: [Data: Data] = [:]
        var seen: Set<URL> = []
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
        for link in links {
            var stale = false
            let url: URL
            do {
                url = try URL(resolvingBookmarkData: link.bookmark, bookmarkDataIsStale: &stale)
            } catch {
                if isGone(error) { dead.insert(link.bookmark) }
                continue
            }
            let kept: Bool = FileAccess.with(url) {
                do {
                    guard try url.checkResourceIsReachable() else { return true }
                } catch {
                    return !isGone(error)
                }
                // The same file listed twice: the second bookmark is dropped.
                guard seen.insert(url.standardizedFileURL).inserted else { return false }
                if stale, let fresh = try? url.bookmarkData() { renewed[link.bookmark] = fresh }
                let values = try? url.resourceValues(forKeys: keys)
                let waiting = values?.ubiquitousItemDownloadingStatus.map { $0 != .current } ?? false
                let document = waiting ? nil : PDFDocument(url: url)
                items.append(PDFItem(
                    url: url,
                    name: url.deletingPathExtension().lastPathComponent,
                    pageCount: document?.pageCount ?? 0,
                    size: Int64(values?.fileSize ?? 0),
                    modified: max(values?.contentModificationDate ?? .distantPast, link.added),
                    isLocked: document?.isLocked ?? false,
                    location: location(of: url, device: device),
                    needsDownload: waiting,
                    linkID: link.id
                ))
                return true
            }
            if !kept { dead.insert(link.bookmark) }
        }
        return (items, dead, renewed)
    }
}

/// Renders and caches first-page thumbnails for the library grid.
enum Thumbnailer {
    private static let cache = NSCache<NSString, UIImage>()

    static func thumbnail(for item: PDFItem, scale: CGFloat) async -> UIImage? {
        let key = "\(item.url.path)|\(item.modified.timeIntervalSince1970)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = await generate(item.url, scale: scale) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    @concurrent
    private nonisolated static func generate(_ url: URL, scale: CGFloat) async -> UIImage? {
        // Each call opens its own document, so rendering off the main thread is safe.
        FileAccess.with(url) {
            // A locked document draws its page as an empty sheet: the card shows a lock instead.
            guard let document = PDFDocument(url: url), !document.isLocked, let page = document.page(at: 0) else { return nil }
            return page.thumbnail(of: CGSize(width: 240 * scale, height: 320 * scale), for: .cropBox)
        }
    }
}
