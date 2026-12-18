import AppKit
import Combine
import Sparkle

/// The parts of Sparkle's updater that the Automatic updates switch sets (tests use a stand-in).
protocol UpdaterSettings: AnyObject {
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var updateCheckInterval: TimeInterval { get set }
}

extension SPUUpdater: UpdaterSettings {}

/// App updates with Sparkle 2 (global rule §15).
///
/// Sparkle reads the newest release's feed (`SUFeedURL`), and installs an update only when its EdDSA signature
/// matches `SUPublicEDKey` (the project's update key) and it is signed by the same Developer ID.
///
/// - Automatic updates on (Settings › Updates, the default): a check once a day, the update downloaded in the
///   background, then Sparkle offers to install it; otherwise it is installed when the user quits. The app never
///   restarts by itself.
/// - Off: no check at all unless the user chooses Check for Updates. Sparkle's own settings are set from the switch
///   at every start and on every change, and a background check that slips through is refused (`mayCheck`).
/// - Debug builds and test runs never check by themselves; a check the user starts still works. Tests never start
///   the updater.
final class Updater: NSObject, ObservableObject {
    static let feedURL = "https://github.com/Fahed-Alhammadi/PDFoundry/releases/latest/download/appcast.xml"
    static let checkInterval: TimeInterval = 86_400

    static let shared = Updater(defaults: .standard, isDevelopment: isDevelopmentRun)

    /// A Debug build or a test run.
    static var isDevelopmentRun: Bool {
        #if DEBUG
        true
        #else
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #endif
    }

    /// The kinds of check Sparkle asks about.
    enum Check {
        /// Check for Updates… or Settings › Check Now.
        case user
        /// The daily check.
        case background
        /// Sparkle's quiet look for information only.
        case probe
    }

    /// False while a check runs, and until the updater is started (never in the test host).
    @Published private(set) var canCheckForUpdates = false
    /// When Sparkle last looked for a new version, nil if never.
    @Published private(set) var lastUpdateCheckDate: Date?

    private let defaults: UserDefaults
    private let isDevelopment: Bool
    private var controller: SPUStandardUpdaterController?
    private var settings: UpdaterSettings?
    private var observers: Set<AnyCancellable> = []

    /// `settings`: a stand-in for Sparkle's updater; nil makes the real one (not started until `start()`).
    init(defaults: UserDefaults, isDevelopment: Bool, settings: UpdaterSettings? = nil) {
        self.defaults = defaults
        self.isDevelopment = isDevelopment
        super.init()
        if let settings {
            self.settings = settings
        } else {
            let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self,
                                                          userDriverDelegate: nil)
            self.controller = controller
            self.settings = controller.updater
        }
    }

    var checksAutomatically: Bool { settings?.automaticallyChecksForUpdates ?? false }
    var downloadsAutomatically: Bool { settings?.automaticallyDownloadsUpdates ?? false }
    var checkInterval: TimeInterval { settings?.updateCheckInterval ?? 0 }

    /// Whether checks and downloads may run by themselves now.
    private var isAutomatic: Bool { !isDevelopment && UpdateSettings.isAutomatic(defaults) }

    /// Sets Sparkle from the Automatic updates switch. Called at start and whenever the switch changes.
    func applySettings() {
        guard let settings else { return }
        let automatic = isAutomatic
        appliedAutomatic = automatic
        settings.updateCheckInterval = Self.checkInterval
        settings.automaticallyChecksForUpdates = automatic
        settings.automaticallyDownloadsUpdates = automatic
    }

    /// Starts the updater once, at launch (not in the test host). Later calls do nothing.
    func start() {
        guard let controller, observers.isEmpty else { return }
        applySettings()
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.canCheckForUpdates = $0 }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.settingsChanged() }
            .store(in: &observers)
        controller.startUpdater()
        refreshLastCheck()
    }

    /// Check for Updates… and Settings › Check Now: Sparkle shows the result either way.
    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        controller?.checkForUpdates(nil)
    }

    /// Whether Sparkle may run a check of this kind now: one the user started always; the others only with
    /// Automatic updates on, and never in a development run.
    func mayCheck(_ check: Check) -> Bool {
        check == .user || isAutomatic
    }

    /// "Last checked" in Settings › Updates.
    static func lastCheckedText(_ date: Date?) -> String {
        date?.formatted(date: .abbreviated, time: .shortened) ?? "Never"
    }

    func refreshLastCheck() {
        lastUpdateCheckDate = controller?.updater.lastUpdateCheckDate
    }

    private var appliedAutomatic: Bool?

    /// Any change to the app's defaults: Sparkle is set again only when the switch's answer changed.
    private func settingsChanged() {
        guard isAutomatic != appliedAutomatic else { return }
        applySettings()
    }
}

extension Updater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        let check: Check = switch updateCheck {
        case .updates: .user
        case .updatesInBackground: .background
        default: .probe
        }
        guard mayCheck(check) else {
            throw NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue),
                          userInfo: [NSLocalizedDescriptionKey: "Automatic updates are off."])
        }
    }

    /// Debug builds only: a local feed for trying an update by hand (`-PDFoundryUpdateFeedURL <url>` at launch).
    /// Release builds always use `SUFeedURL`.
    func feedURLString(for updater: SPUUpdater) -> String? {
        #if DEBUG
        defaults.string(forKey: "PDFoundryUpdateFeedURL")
        #else
        nil
        #endif
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        refreshLastCheck()
    }
}
