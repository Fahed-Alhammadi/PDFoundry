import AppKit
import Testing
@testable import PDFoundry

/// What the hands-on pass found (2026-12-17): the File menu showed Open Recent twice, Open Recent filled up with the
/// test runs' temporary files, and a test document's window came back when the Debug app was launched.
@MainActor
@Suite(.serialized)
struct TestHostHygieneTests {
    /// AppKit adds its own Open Recent next to Open…; the menu bar must not add a second one.
    @Test func fileMenuHasOneOpenRecent() throws {
        let menu = try #require(NSApp.mainMenu?.item(withTitle: "File")?.submenu)
        let recents = menu.items.filter { $0.title == "Open Recent" }
        #expect(recents.count == 1)
    }

    /// Recent files inside the temporary folder (where the tests write theirs) are dropped; others stay, in order.
    @Test func recentsInTheTemporaryFolderAreDropped() throws {
        let temporary = URL(filePath: "/private/var/folders/x/T/", directoryHint: .isDirectory)
        let a = URL(filePath: "/Users/someone/Documents/Lease.pdf")
        let b = URL(filePath: "/private/var/folders/x/T/MenuTests-1/One.pdf")
        let c = URL(filePath: "/Volumes/Disk/Invoice.pdf")
        let d = URL(filePath: "/var/folders/x/T/ToolsTests-2/Two.pdf")  // the same folder, without /private
        #expect(DebugLeftovers.recentsToKeep([a, b, c, d], temporary: temporary) == [a, c])
    }

    /// Windows the tests open are not saved for the next launch.
    @Test func testHostWindowsAreNotRestorable() throws {
        let folder = try MarkupFixture.folder("TestHostHygieneTests")
        let url = try MarkupFixture.write(MarkupFixture.textPDF(["Page"]), named: "Plain.pdf", in: folder)
        let document = try PDFoundryDocument(contentsOf: url, ofType: "com.adobe.pdf")
        let controller = DocumentWindowController(document: document)
        document.addWindowController(controller)
        defer { if let window = controller.window { TestCanvas.release(window) }; document.close() }
        #expect(controller.window?.isRestorable == false)
    }
}
