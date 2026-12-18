import AppKit
import Testing
@testable import PDFoundry

/// Settings and About: the version shown on About (no build number), the bundled license, notices and release notes,
/// About's rows (global rule §11), copying the version, the Automatic updates default, the Settings tabs, the
/// Appearance choice, and the menu items that open both windows. Nothing here touches the real clipboard or the
/// app's own defaults: tests use a named pasteboard and a defaults suite of their own.
@MainActor
@Suite(.serialized)
struct AboutTests {
    // MARK: About

    /// The app's version as the bundle states it (X.Y.Z, no build number).
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }

    @Test func aboutVersionHasNoBuildNumber() {
        #expect(AboutContent.versionLabel == "Version \(version)")
        #expect(!AboutContent.versionLabel.contains("("))
    }

    @Test func licenseAndNoticesAreBundled() throws {
        let license = try #require(BundledText.load("LICENSE"))
        #expect(license.contains("MIT License"))
        #expect(license.contains("Fahed Alhammadi"))
        let notices = try #require(BundledText.load("ThirdPartyNotices"))
        #expect(notices.contains("Sparkle"))
        let notes = try #require(BundledText.load("WhatsNew"))
        #expect(notes.contains("Mac"))
    }

    @Test func missingTextIsNil() {
        #expect(BundledText.load("NoSuchFile") == nil)
    }

    /// Support, Project, Legal, in the standard's order and wording; no Rate row (not in a store); ↗ rows open the
    /// project's pages, › rows show bundled text.
    @Test func aboutRowsFollowTheStandard() throws {
        let sections = AboutContent.sections()
        #expect(sections.map(\.title) == ["Support", "Project", "Legal"])
        #expect(sections.map { $0.rows.map(\.title) } == [
            ["Help and documentation", "Send feedback"],
            ["Official website", "Source code", "What's new"],
            ["Privacy policy", "Software license", "Third-party licenses"],
        ])
        let rows = Dictionary(uniqueKeysWithValues: sections.flatMap(\.rows).map { ($0.title, $0) })
        #expect(rows["Help and documentation"]?.link == AppInfo.help)
        #expect(rows["Send feedback"]?.link == AppInfo.feedback)
        #expect(rows["Official website"]?.link == AppInfo.website)
        #expect(rows["Source code"]?.link == AppInfo.repository)
        #expect(rows["Privacy policy"]?.link == AppInfo.privacy)
        #expect(rows["Software license"]?.detail == "MIT")
        #expect(rows["Software license"]?.page?.text.contains("MIT License") == true)
        #expect(rows["Third-party licenses"]?.page?.text.contains("Sparkle") == true)
        #expect(rows["What's new"]?.page?.title == "What's New in \(version)")
        #expect(!rows.keys.contains { $0.hasPrefix("Rate") })
    }

    /// A row whose text is not in the bundle is left out, never shown dead.
    @Test func rowsWithoutTheirTextAreHidden() {
        let sections = AboutContent.sections(bundle: Bundle(for: BundleMarker.self))
        let titles = sections.flatMap(\.rows).map(\.title)
        #expect(!titles.contains("What's new"))
        #expect(!titles.contains("Software license"))
        #expect(!titles.contains("Third-party licenses"))
        #expect(titles.contains("Privacy policy"))
    }

    @Test func copyingTheVersionCopiesTheNumberOnly() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.pdfoundry.tests.about-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        AboutContent.copyVersion(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == version)
    }

    @Test func aboutWindowFollowsTheStandard() throws {
        let controller = AboutWindowController()
        let window = try #require(controller.window)
        defer { window.close() }
        #expect(window.title == "About PDFoundry")
        #expect((560...640).contains(window.contentLayoutRect.width))
    }

    // MARK: Settings

    @Test func autoUpdateDefaultsToOn() throws {
        let name = "io.pdfoundry.tests.settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(UpdateSettings.key == "autoUpdate")
        #expect(UpdateSettings.isAutomatic(defaults))
        defaults.set(false, forKey: UpdateSettings.key)
        #expect(!UpdateSettings.isAutomatic(defaults))
        defaults.set(true, forKey: UpdateSettings.key)
        #expect(UpdateSettings.isAutomatic(defaults))
    }

    @Test func settingsHasThreeTabs() throws {
        let folder = try MarkupFixture.folder("AboutTests")
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = SignatureLibrary(root: folder)
        let controller = SettingsWindowController(library: library)
        let window = try #require(controller.window)
        defer { window.close() }
        #expect(controller.tabTitles == ["General", "Signatures", "Updates"])
    }

    @Test(arguments: [(Appearance.system, nil), (.light, NSAppearance.Name.aqua), (.dark, .darkAqua)]
          as [(Appearance, NSAppearance.Name?)])
    func appearanceMapsToTheSystemLook(_ choice: Appearance, _ name: NSAppearance.Name?) {
        #expect(choice.nsAppearance?.name == name)
    }

    @Test func savedAppearanceIsRead() throws {
        let name = "io.pdfoundry.tests.appearance-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(Appearance.saved(in: defaults) == .system)
        defaults.set("dark", forKey: SettingsKey.appearance)
        #expect(Appearance.saved(in: defaults) == .dark)
        defaults.set("nonsense", forKey: SettingsKey.appearance)
        #expect(Appearance.saved(in: defaults) == .system)
    }

    /// Settings › Signatures › New Signature opens the pad even when signatures are saved.
    @Test func newSignatureFromSettingsStartsOnThePad() throws {
        let folder = try MarkupFixture.folder("AboutTests")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SignatureStore(kind: .signature, root: folder)
        store.add(Self.ink())
        #expect(store.signatures.count == 1)
        #expect(SignatureSheetModel(store: store, purpose: .save).screen == .list)
        #expect(SignatureSheetModel(store: store, purpose: .save, start: .pad).screen == .pad)
    }

    // MARK: Menu

    @Test func menuOpensAboutAndSettings() throws {
        let menu = MainMenu.build()
        let app = try #require(menu.items.first?.submenu)
        let about = try #require(app.items.first { $0.title == "About PDFoundry" })
        #expect(about.action == #selector(AppDelegate.showAboutWindow(_:)))
        let settings = try #require(app.items.first { $0.title == "Settings…" })
        #expect(settings.action == #selector(AppDelegate.showSettingsWindow(_:)))
        let delegate = AppDelegate()
        #expect(delegate.validateMenuItem(about))
        #expect(delegate.validateMenuItem(settings))
    }

    // MARK: Helpers

    private static func ink() -> NSImage {
        let image = NSImage(size: CGSize(width: 60, height: 20))
        image.lockFocus()
        NSColor.black.setFill()
        CGRect(x: 5, y: 8, width: 50, height: 4).fill()
        image.unlockFocus()
        return image
    }
}

/// The test bundle, which carries none of the app's texts.
private final class BundleMarker {}
