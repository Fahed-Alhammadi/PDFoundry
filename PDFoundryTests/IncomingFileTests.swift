import Foundation
import Testing
import UIKit
@testable import PDFoundry

/// A PDF handed over by another app (Files, Mail, the share sheet): it opens, or the library says why it can't.
@MainActor
struct IncomingFileTests {
    private let folder: URL
    private let library: URL
    private let elsewhere: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "IncomingFileTests-\(UUID().uuidString)")
        library = folder.appending(path: "Library")
        elsewhere = folder.appending(path: "Elsewhere")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    }

    private func makeStore() -> DocumentStore {
        DocumentStore(directory: library, linksFile: folder.appending(path: "opened.json"), copyRoots: [])
    }

    @Test func aReadablePDFIsShownInTheReader() async throws {
        let url = elsewhere.appending(path: "Lease.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
            .pdfData { $0.beginPage() }
            .write(to: url)
        let store = makeStore()
        await store.receive(url)
        #expect(store.pendingOpen?.standardizedFileURL == url.standardizedFileURL)
        #expect(store.openFailure == nil)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func aFileThatCantBeOpenedIsExplainedByName() async throws {
        let url = elsewhere.appending(path: "Notes.pdf")
        try Data("not a PDF".utf8).write(to: url)
        let store = makeStore()
        await store.receive(url)
        #expect(store.pendingOpen == nil)
        #expect(store.openFailure?.name == "Notes")
        #expect(store.openFailure?.reason.isEmpty == false)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func aFileThatIsGoneIsExplainedToo() async {
        let store = makeStore()
        await store.receive(elsewhere.appending(path: "Missing.pdf"))
        #expect(store.pendingOpen == nil)
        #expect(store.openFailure?.name == "Missing")
    }
}
