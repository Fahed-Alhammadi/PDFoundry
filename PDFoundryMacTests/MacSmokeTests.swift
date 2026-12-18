import Foundation
import Testing

struct MacSmokeTests {
    @Test func bundleIdentifierAndVersion() {
        #expect(Bundle.main.bundleIdentifier?.hasPrefix("io.pdfoundry.desktop") == true)
        // X.Y.Z from the Mac target's own MARKETING_VERSION (scripts/check-desktop-version.sh keeps it equal to the
        // Windows and Linux app's version), never written here so a release doesn't break the test.
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        #expect(version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil)
        #expect(version != "1.1.0" && !version.hasPrefix("1."), "the Mac app has its own version, not the iOS app's")
    }
}

extension MacSmokeTests {
    @Test func appIsSandboxed() {
        #expect(ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil)
        #expect(NSHomeDirectory().contains("/Library/Containers/"))
    }
}
