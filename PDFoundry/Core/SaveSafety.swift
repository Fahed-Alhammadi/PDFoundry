import CryptoKit
import UIKit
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
        /// SHA-256 of the bytes the file held before (the copy), so a write that never started isn't offered.
        var previous: Data?
        /// The file's name without ".pdf", for the question at launch.
        var name: String
        var created: Date
    }

    /// A record whose file doesn't hold what was being written: the write was interrupted.
    struct Pending: Identifiable, Sendable {
        let record: Record
        /// The file, if it can still be found.
        let target: URL?
        /// The file was written again well after this save began (another app or device changed it since), so
        /// putting the old version back would throw that newer change away.
        var changedSince = false
        var id: String { record.id }
    }

    func copyURL(for record: Record) -> URL { folder.appending(path: record.id + ".pdf") }
    private func recordURL(for id: String) -> URL { folder.appending(path: id + ".json") }

    /// Saves `previous` (the file's bytes now) before `data` is written over `target`.
    func begin(target: URL, previous: Data, writing data: Data) throws -> Record {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = Record(id: UUID().uuidString, bookmark: try target.bookmarkData(), expected: FileCheck.hash(data),
                            previous: FileCheck.hash(previous), name: target.deletingPathExtension().lastPathComponent,
                            created: .now)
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

    /// Records left by interrupted writes, read away from the main thread. A record is removed without asking when
    /// its file holds the new bytes (the write finished, the clean-up didn't) or still the old ones (the write never
    /// started). A file that can't be read right now (not downloaded, its provider signed out) is left for later.
    @concurrent
    func pending() async -> [Pending] {
        records().compactMap { record in
            guard FileManager.default.fileExists(atPath: copyURL(for: record).path) else {
                finish(record)
                return nil
            }
            var stale = false
            guard let target = try? URL(resolvingBookmarkData: record.bookmark, bookmarkDataIsStale: &stale) else {
                // The file is gone: the old version can still be kept as a new document.
                return Pending(record: record, target: nil)
            }
            // The date too is only told to an app that has access to the file.
            let (current, modified): (Data?, Date?) = FileAccess.with(target) {
                var data: Data?
                var error: NSError?
                // Coordinated, so a file in iCloud is downloaded first rather than taken for a broken one.
                NSFileCoordinator().coordinate(readingItemAt: target, options: [], error: &error) { data = try? Data(contentsOf: $0) }
                return (data, FileStamp.read(target)?.date)
            }
            guard let current else { return nil }
            let hash = FileCheck.hash(current)
            if hash == record.expected || hash == record.previous {
                finish(record)
                return nil
            }
            let changedSince = modified.map { $0.timeIntervalSince(record.created) > 120 } ?? false
            return Pending(record: record, target: target, changedSince: changedSince)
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
                // Read back: only a file that certainly holds the old version again counts as restored.
                written = (try? previous.write(to: url)) != nil && (try? Data(contentsOf: url)) == previous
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

/// The writes of one open document: one at a time, each checked against the baseline inside a coordinated write,
/// and the baseline moved on after each write. Used from the main thread (explicit actions) and from a background
/// task (autosave); the lock keeps them in order.
nonisolated final class SaveChannel: @unchecked Sendable {
    struct Job: Sendable {
        var data: Data
        var url: URL
        /// The file is in PDFoundry's own folder: a temporary file is swapped in (no recovery copy needed).
        var atomic: Bool
        var recovery: Recovery?
        /// Replace: write without comparing with the baseline.
        var force: Bool
        /// For an autosave: the channel's `generation` when it was queued. It isn't written once that has moved on. Nil for
        /// a write that was asked for (Revert, Protect, Replace), which holds the newest state.
        var generation: Int?
    }

    /// `superseded`: something newer was written or read since the job was made, so it was left out.
    enum Outcome: Equatable, Sendable { case written, changed, missing, superseded, failed(WriteFailure) }

    private let lock = NSLock()
    private var baseline: FileBaseline?
    private var generationNow = 0

    /// Moves on whenever autosaves made before are out of date: after a write that was asked for, and with a new baseline.
    var generation: Int { lock.withLock { generationNow } }

    /// The file was read again, or another one took its place. Waits for a write in progress.
    func setBaseline(_ value: FileBaseline?) {
        lock.withLock {
            baseline = value
            generationNow += 1
        }
    }

    /// Autosaves made before now are not written any more. Waits for a write in progress.
    func outdateWrites() {
        lock.withLock { generationNow += 1 }
    }

    /// The same write, away from the calling actor.
    @concurrent
    func writeInBackground(_ job: Job) async -> Outcome {
        write(job)
    }

    /// Writes `job.data` over the file, coordinated so iCloud Drive and other apps see one complete change. Unless
    /// `force` is set, the file is first compared with the baseline, inside the same coordinated write, and left
    /// alone if something else changed it.
    func write(_ job: Job) -> Outcome {
        lock.withLock {
            if let generation = job.generation, generation != generationNow { return .superseded }
            var outcome = Outcome.failed(.other)
            var written: FileBaseline?
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: job.url, options: .forReplacing, error: &error) { target in
                if !job.force, let baseline {
                    switch FileCheck.check(target, against: baseline) {
                    case .changed:
                        outcome = .changed
                        return
                    case .missing:
                        outcome = .missing
                        return
                    case .unchanged:
                        break
                    }
                }
                if let failure = PDFOperations.overwrite(target, with: job.data, atomic: job.atomic, recovery: job.recovery) {
                    outcome = .failed(failure)
                } else {
                    outcome = .written
                    written = FileBaseline(data: job.data, stamp: FileStamp.read(target))
                }
            }
            // The coordinator itself was refused: the block above never ran.
            if let error { outcome = .failed(WriteFailure(error)) }
            if let written {
                baseline = written
                // Only once it is in the file: when it failed, an autosave on its way is still the newest.
                if job.generation == nil { generationNow += 1 }
            }
            return outcome
        }
    }
}

/// Ends a background task once, whichever comes first: the work finishing or the system running out of time.
final class BackgroundToken {
    private var end: (() -> Void)?

    init(end: @escaping () -> Void) {
        self.end = end
    }

    func finish() {
        end?()
        end = nil
    }
}

/// Asks the system for time to finish work after the app leaves the foreground.
protocol BackgroundGuard: AnyObject {
    /// Begins a task. `onExpire` runs on the main actor if the system runs out of time first; the task is then
    /// already ended.
    func begin(onExpire: @escaping @MainActor () -> Void) -> BackgroundToken
}

/// UIApplication's background tasks.
final class AppBackgroundGuard: BackgroundGuard {
    func begin(onExpire: @escaping @MainActor () -> Void) -> BackgroundToken {
        var identifier = UIBackgroundTaskIdentifier.invalid
        var token: BackgroundToken?
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Save PDF") {
            MainActor.assumeIsolated {
                onExpire()
                token?.finish()
            }
        }
        let made = BackgroundToken {
            if identifier != .invalid { UIApplication.shared.endBackgroundTask(identifier) }
            identifier = .invalid
        }
        token = made
        return made
    }
}
