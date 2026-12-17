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
