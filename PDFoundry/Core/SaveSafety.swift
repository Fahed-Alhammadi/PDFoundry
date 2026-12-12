import CryptoKit
import Foundation

/// What the file system says about a file without reading it: its modification date and size. Some providers
/// report no date; such a stamp is never trusted on its own.
nonisolated struct FileStamp: Equatable, Sendable {
    var date: Date?
    var size: Int?

    /// Both parts are known, so two equal stamps can be taken to mean an unchanged file.
    var isComplete: Bool { date != nil && size != nil }

    static func read(_ url: URL) -> FileStamp? {
        // A URL caches the values it read once; a file changed since must be asked again.
        var url = url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        return FileStamp(date: values.contentModificationDate, size: values.fileSize)
    }
}

/// The file as PDFoundry last read or wrote it: its stamp and a SHA-256 of its bytes.
nonisolated struct FileBaseline: Equatable, Sendable {
    var stamp: FileStamp?
    var hash: Data

    init(stamp: FileStamp?, hash: Data) {
        self.stamp = stamp
        self.hash = hash
    }

    init(data: Data, stamp: FileStamp?) {
        self.init(stamp: stamp, hash: FileCheck.hash(data))
    }
}

/// Checks, right before a write, whether another app or device changed a file since PDFoundry read it.
nonisolated enum FileCheck {
    enum Result: Equatable, Sendable {
        /// Unchanged: the baseline to keep (its stamp brought up to date when only the date moved).
        case unchanged(FileBaseline)
        case changed
        /// The file is gone or can't be read.
        case missing
    }

    static func hash(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    /// The baseline of the file as it is on disk now.
    static func baseline(of url: URL, stamp: (URL) -> FileStamp? = FileStamp.read) -> FileBaseline? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return FileBaseline(data: data, stamp: stamp(url))
    }

    /// Same stamp (fully known): unchanged, without reading. Otherwise the bytes are read and their hash decides,
    /// so a file that was only touched is not a conflict, and a provider without dates is still checked.
    static func check(_ url: URL, against baseline: FileBaseline, stamp: (URL) -> FileStamp? = FileStamp.read) -> Result {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let now = stamp(url)
        if let now, now.isComplete, now == baseline.stamp { return .unchanged(baseline) }
        guard let data = try? Data(contentsOf: url) else { return .missing }
        guard hash(data) == baseline.hash else { return .changed }
        return .unchanged(FileBaseline(stamp: now, hash: baseline.hash))
    }
}

/// Copies of files kept while they are overwritten in place, so a write cut short (the app killed, the device
/// switched off) can be undone at the next launch. Files outside PDFoundry's folder are overwritten, not
/// replaced, to keep their identity in the Files app, so the old bytes would otherwise exist only in memory.
///
/// Each write leaves `<id>.pdf` (the file's bytes exactly as they were on disk, so a protected file stays
/// encrypted) and `<id>.json` (where the file is and the hash of what is being written). Both go once the new
/// bytes are read back from the file.
nonisolated struct Recovery: Sendable {
    let folder: URL

    static let shared = Recovery(folder: URL.applicationSupportDirectory.appending(path: "Recovery"))

    struct Record: Codable, Equatable, Sendable {
        var id: String
        /// A bookmark to the file being written.
        var bookmark: Data
        /// SHA-256 of the bytes being written.
        var expected: Data
        /// The file's name without ".pdf", for the question at launch.
        var name: String
        var created: Date
    }

    /// A record whose file doesn't hold what was being written: the write was interrupted.
    struct Pending: Identifiable, Sendable {
        let record: Record
        /// The file, if it can still be found.
        let target: URL?
        var id: String { record.id }
    }

    func copyURL(for record: Record) -> URL { folder.appending(path: record.id + ".pdf") }
    private func recordURL(for id: String) -> URL { folder.appending(path: id + ".json") }

    /// Saves `previous` (the file's bytes now) before `data` is written over `target`.
    func begin(target: URL, previous: Data, writing data: Data) throws -> Record {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = Record(id: UUID().uuidString, bookmark: try target.bookmarkData(), expected: FileCheck.hash(data),
                            name: target.deletingPathExtension().lastPathComponent, created: .now)
        do {
            try previous.write(to: copyURL(for: record), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try JSONEncoder().encode(record).write(to: recordURL(for: record.id), options: .atomic)
        } catch {
            finish(record)
            throw error
        }
        return record
    }

    /// The write is done (or undone): the copy and the record go.
    func finish(_ record: Record) {
        try? FileManager.default.removeItem(at: recordURL(for: record.id))
        try? FileManager.default.removeItem(at: copyURL(for: record))
    }

    func records() -> [Record] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(Record.self, from: Data(contentsOf: $0)) }
            .sorted { $0.created < $1.created }
    }

    /// Records left by interrupted writes. A record whose file already holds the new bytes (the write finished
    /// but the app stopped before cleaning up) is removed here.
    func pending() -> [Pending] {
        records().compactMap { record in
            var stale = false
            let target = try? URL(resolvingBookmarkData: record.bookmark, bookmarkDataIsStale: &stale)
            if let target {
                let current = FileAccess.with(target) { try? Data(contentsOf: target) }
                if let current, FileCheck.hash(current) == record.expected {
                    finish(record)
                    return nil
                }
            }
            guard FileManager.default.fileExists(atPath: copyURL(for: record).path) else {
                finish(record)
                return nil
            }
            return Pending(record: record, target: target)
        }
    }

    /// The saved copy's bytes.
    func previousData(of pending: Pending) -> Data? {
        try? Data(contentsOf: copyURL(for: pending.record))
    }

    /// Writes the saved copy back over the file (coordinated, keeping the file's identity) and removes the record.
    @discardableResult
    func restore(_ pending: Pending) -> Bool {
        guard let target = pending.target, let previous = previousData(of: pending) else { return false }
        let written: Bool = FileAccess.with(target) {
            var written = false
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &error) { url in
                written = (try? previous.write(to: url)) != nil
            }
            return written
        }
        if written { finish(pending.record) }
        return written
    }

    /// Keeps the file as it is now.
    func discard(_ pending: Pending) {
        finish(pending.record)
    }
}
