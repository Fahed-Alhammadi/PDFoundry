import AppKit
import Foundation
import Testing
@testable import PDFoundry

/// Updates (global rule §15): the feed, the project's update key, and the Automatic updates switch. Nothing here goes
/// online: no updater is started, and every test that changes a setting uses a defaults suite of its own.
@MainActor
@Suite(.serialized)
struct UpdaterTests {
    /// The raw Ed25519 public key in the project's update key (the last 32 bytes of its DER), shared with the
    /// Windows/Linux updater. The sandboxed test host cannot read the repository, so it is written here.
    private static let projectKey: [UInt8] = [
        0xa2, 0xbb, 0x0d, 0x2f, 0xf7, 0xbd, 0xf6, 0x7d, 0x9f, 0x25, 0x12, 0xe9, 0xb0, 0x28, 0x98, 0x38,
        0xfd, 0x39, 0x4f, 0x6f, 0x08, 0xfe, 0x90, 0x09, 0xc7, 0x0d, 0x22, 0x7f, 0xd5, 0x60, 0xae, 0xbd,
    ]

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "io.pdfoundry.tests.updater-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test func feedURLIsLatestAppcast() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(info["SUFeedURL"] as? String
                == "https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest/download/appcast.xml")
        #expect(Updater.feedURL == info["SUFeedURL"] as? String)
    }

    @Test func publicKeyMatchesProjectKey() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let key = try #require(info["SUPublicEDKey"] as? String)
        let raw = try #require(Data(base64Encoded: key))
        #expect(raw.count == 32)
        #expect([UInt8](raw) == Self.projectKey)
    }

    /// The app starts the updater itself, so Sparkle never asks its own question and the switch decides; installs
    /// in the sandbox go through Sparkle's installer service.
    @Test func infoPlistLetsTheSwitchDecide() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(info["SUEnableAutomaticChecks"] as? Bool == false)
        #expect(info["SUEnableInstallerLauncherService"] as? Bool == true)
        #expect(info["SUEnableDownloaderService"] == nil, "the app has its own network entitlement")
    }

    @Test func switchOnChecksDailyAndDownloads() throws {
        try withDefaults { defaults in
            let updater = Updater(defaults: defaults, isDevelopment: false, settings: FakeSettings())
            updater.applySettings()
            #expect(updater.checksAutomatically)
            #expect(updater.downloadsAutomatically)
            #expect(updater.checkInterval == 86_400)
            #expect(updater.mayCheck(.background))
            #expect(updater.mayCheck(.user))
        }
    }

    @Test func switchOffStopsAutomaticChecks() throws {
        try withDefaults { defaults in
            defaults.set(false, forKey: UpdateSettings.key)
            let updater = Updater(defaults: defaults, isDevelopment: false, settings: FakeSettings())
            updater.applySettings()
            #expect(!updater.checksAutomatically)
            #expect(!updater.downloadsAutomatically)
            // Even if Sparkle schedules one, a background check is refused; a check the user asks for still runs.
            #expect(!updater.mayCheck(.background))
            #expect(!updater.mayCheck(.probe))
            #expect(updater.mayCheck(.user))
            // Turned on again.
            defaults.set(true, forKey: UpdateSettings.key)
            updater.applySettings()
            #expect(updater.checksAutomatically)
            #expect(updater.mayCheck(.background))
        }
    }

    /// Debug builds and test runs never check the real feed by themselves.
    @Test func developmentBuildsNeverCheckByThemselves() throws {
        try withDefaults { defaults in
            let updater = Updater(defaults: defaults, isDevelopment: true, settings: FakeSettings())
            updater.applySettings()
            #expect(!updater.checksAutomatically)
            #expect(!updater.mayCheck(.background))
            #expect(updater.mayCheck(.user))
        }
        #expect(Updater.isDevelopmentRun, "this test run is a development run")
    }

    @Test func lastCheckedReadsNeverUntilAFirstCheck() {
        #expect(Updater.lastCheckedText(nil) == "Never")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Updater.lastCheckedText(date) == date.formatted(date: .abbreviated, time: .shortened))
    }

    /// The menu item goes to the app delegate, enabled only when Sparkle can check (never in the test host, where
    /// the updater is not started).
    @Test func checkForUpdatesMenuItemIsWired() throws {
        let menu = MainMenu.build()
        let app = try #require(menu.items.first?.submenu)
        let item = try #require(app.items.first { $0.title == "Check for Updates…" })
        #expect(item.action == #selector(AppDelegate.checkForUpdates(_:)))
        let delegate = AppDelegate()
        #expect(delegate.validateMenuItem(item) == Updater.shared.canCheckForUpdates)
        #expect(!Updater.shared.canCheckForUpdates)
    }
}

/// Stands in for Sparkle's updater, so no test ever creates one that could go online.
private final class FakeSettings: UpdaterSettings {
    var automaticallyChecksForUpdates = false
    var automaticallyDownloadsUpdates = false
    var updateCheckInterval: TimeInterval = 0
}
