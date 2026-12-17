import Foundation
import Testing
@testable import PDFoundry

/// Pinned files on the start window: kept as bookmarks, so a pin follows its file when it is renamed or moved.
@MainActor
@Suite(.serialized)
struct PinStoreTests {
    private let folder: URL
    private let pinsFile: URL

    init() throws {
        folder = try MarkupFixture.folder("PinStoreTests")
        pinsFile = folder.appending(path: "Support/PinnedFiles.json")
    }

    private func file(_ name: String) throws -> URL {
        try MarkupFixture.write(MarkupFixture.textPDF(["Pinned"]), named: name, in: folder)
    }

    private func same(_ a: [URL], _ b: [URL]) -> Bool {
        a.map { $0.resolvingSymlinksInPath().path } == b.map { $0.resolvingSymlinksInPath().path }
    }

    @Test func pinSurvivesRename() throws {
        let url = try file("Lease.pdf")
        let store = PinStore(file: pinsFile)
        try store.pin(url)
        #expect(same(store.pinned, [url]))
        #expect(FileManager.default.fileExists(atPath: pinsFile.path), "kept on disk")

        // Renamed and moved into another folder, as in the Finder.
        let moved = folder.appending(path: "Contracts")
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        let renamed = moved.appending(path: "Lease 2027.pdf")
        try FileManager.default.moveItem(at: url, to: renamed)

        // A new run reads the pins from disk and finds the file where it is now.
        let next = PinStore(file: pinsFile)
        #expect(same(next.pinned, [renamed]))
        #expect(next.isPinned(renamed))
        #expect(!next.isPinned(url))
        // The renewed bookmark is saved: a third run finds it too.
        #expect(same(PinStore(file: pinsFile).pinned, [renamed]))
    }

    @Test func pinsKeepTheirOrderAndUnpin() throws {
        let a = try file("A.pdf"), b = try file("B.pdf"), c = try file("C.pdf")
        let store = PinStore(file: pinsFile)
        try store.pin(b)
        try store.pin(a)
        try store.pin(b)
        try store.pin(c)
        #expect(same(store.pinned, [b, a, c]), "in pin order, each once")
        store.unpin(a)
        #expect(same(store.pinned, [b, c]))
        #expect(same(PinStore(file: pinsFile).pinned, [b, c]))
    }

    @Test func pinOfADeletedFileIsDropped() throws {
        let a = try file("A.pdf"), b = try file("B.pdf")
        let store = PinStore(file: pinsFile)
        try store.pin(a)
        try store.pin(b)
        try FileManager.default.removeItem(at: a)
        store.refresh()
        #expect(same(store.pinned, [b]))
        #expect(same(PinStore(file: pinsFile).pinned, [b]), "dropped on disk too")
    }

    /// How many pins are kept on disk (listed or not).
    private func keptCount() throws -> Int {
        try JSONDecoder().decode([Data].self, from: Data(contentsOf: pinsFile)).count
    }

    @Test func pinOnADiskThatIsntConnectedIsKept() throws {
        let a = try file("A.pdf")
        let offline = PinStore(file: pinsFile, volumeIsMounted: { _ in false })
        try offline.pin(a)
        // As if its disk were ejected: the file can't be found, but its disk isn't there either.
        try FileManager.default.removeItem(at: a)
        offline.refresh()
        #expect(offline.pinned.isEmpty, "not listed")
        #expect(try keptCount() == 1, "but kept for when the disk is back")
        #expect(PinStore(file: pinsFile, volumeIsMounted: { _ in false }).pinned.isEmpty)
        #expect(try keptCount() == 1)
        // The disk is there and the file isn't: gone.
        #expect(PinStore(file: pinsFile, volumeIsMounted: { _ in true }).pinned.isEmpty)
        #expect(try keptCount() == 0)
    }

    /// Only "no such file" on a connected disk drops a pin. Any other error resolving it (no permission, a damaged
    /// bookmark, a server that doesn't answer) keeps the pin, unlisted, for a later try.
    @Test func onlyAMissingFileDropsAPin() {
        let missing = CocoaError(.fileReadNoSuchFile)
        #expect(PinStore.resolutionAfterFailure(missing, volumeIsMounted: true) == .gone)
        #expect(PinStore.resolutionAfterFailure(CocoaError(.fileNoSuchFile), volumeIsMounted: true) == .gone)
        #expect(PinStore.resolutionAfterFailure(missing, volumeIsMounted: false) == .unreachable, "its disk isn't connected")
        #expect(PinStore.resolutionAfterFailure(CocoaError(.fileReadNoPermission), volumeIsMounted: true) == .unreachable)
        #expect(PinStore.resolutionAfterFailure(CocoaError(.fileReadCorruptFile), volumeIsMounted: true) == .unreachable)
        #expect(PinStore.resolutionAfterFailure(URLError(.timedOut), volumeIsMounted: true) == .unreachable)
    }

    @Test func aBookmarkThatCantBeReadIsKept() throws {
        let a = try file("A.pdf")
        try FileManager.default.createDirectory(at: pinsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = PinStore(file: pinsFile)
        try store.pin(a)
        // A damaged bookmark next to a good one, as a later run finds them.
        var saved = try JSONDecoder().decode([Data].self, from: Data(contentsOf: pinsFile))
        saved.append(Data("not a bookmark".utf8))
        try JSONEncoder().encode(saved).write(to: pinsFile)
        let next = PinStore(file: pinsFile, volumeIsMounted: { _ in true })
        #expect(same(next.pinned, [a]), "only the good one is listed")
        #expect(try keptCount() == 2, "the other is kept, not dropped")
    }

    @Test func volumeOfABookmarkIsReadFromIt() throws {
        let a = try file("A.pdf")
        let bookmark = try a.bookmarkData(options: [], includingResourceValuesForKeys: [.volumeURLKey], relativeTo: nil)
        #expect(PinStore.isVolumeMounted(bookmark))
    }

    @Test func aPlainBookmarkOnlyInsideTheContainer() throws {
        struct NoScope: Error {}
        let container = URL(filePath: "/Users/someone/Library/Containers/app/Data", directoryHint: .isDirectory)
        let scoped: (URL) throws -> Data = { _ in throw NoScope() }
        let plain: (URL) throws -> Data = { _ in Data([1]) }
        #expect(try PinStore.bookmark(for: container.appending(path: "tmp/A.pdf"), in: container, scoped: scoped, plain: plain) == Data([1]))
        #expect(throws: PinStore.PinError.self) {
            try PinStore.bookmark(for: URL(filePath: "/Users/someone/Documents/A.pdf"), in: container, scoped: scoped, plain: plain)
        }
        #expect(try PinStore.bookmark(for: URL(filePath: "/x/A.pdf"), in: container, scoped: { _ in Data([2]) }, plain: plain) == Data([2]))
    }

    @Test func aPinThatFailsIsReported() throws {
        let model = StartModel(pins: PinStore(file: pinsFile))
        var messages: [String] = []
        model.report = { messages.append($0) }
        // A file the app has no access to (and that doesn't exist): no bookmark can be made.
        model.togglePin(URL(filePath: "/nonexistent-\(UUID().uuidString)/Report.pdf"))
        #expect(messages.count == 1)
        #expect(messages.first?.contains("Report") == true)
        #expect(model.pinned.isEmpty)
    }

    @Test func startWindowListsPinnedFilesOnce() throws {
        let a = try file("A.pdf"), b = try file("B.pdf")
        let pins = PinStore(file: pinsFile)
        let model = StartModel(pins: pins)
        model.recentURLs = { [a, b] }
        model.refresh()
        #expect(model.pinned.isEmpty)
        #expect(same(model.recent, [a, b]))
        model.togglePin(b)
        #expect(same(model.pinned, [b]))
        #expect(same(model.recent, [a]), "a pinned file is listed under Pinned only")
        #expect(model.isPinned(b))
        model.togglePin(b)
        #expect(model.pinned.isEmpty)
        #expect(same(model.recent, [a, b]))
    }

    @Test func droppingOpensOnlyPDFs() throws {
        let pdf = try file("A.pdf")
        let text = folder.appending(path: "notes.txt")
        try Data("x".utf8).write(to: text)
        let model = StartModel(pins: PinStore(file: pinsFile))
        var opened: [URL] = []
        #expect(model.openDropped([pdf, text]) { opened.append($0) })
        #expect(opened == [pdf])
        #expect(!model.openDropped([text]) { opened.append($0) })
    }
}
