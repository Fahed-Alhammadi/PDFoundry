import Foundation
import Testing

struct MacSmokeTests {
    @Test func bundleIdentifierAndVersion() {
        #expect(Bundle.main.bundleIdentifier?.hasPrefix("io.pdfoundry.desktop") == true)
        #expect(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == "2.0.0")
    }
}
