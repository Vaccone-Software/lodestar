@testable import lodestar
@testable import LodestarCore
@testable import LodestarNavigator
import XCTest

final class InstalledBrowsersTests: XCTestCase {
    func testFirefoxIsOpenedOnItsProfileAndNothingElse() {
        XCTAssertEqual(BrowserProfiles.firefoxArguments(app: "Firefox", profile: "/p/work", url: "https://example.com"),
                       ["-na", "Firefox", "--args", "--profile", "/p/work", "https://example.com"],
                       "-P opens the profile chooser, and -no-remote keeps the link from the Firefox already running")
        XCTAssertEqual(BrowserProfiles.firefoxArguments(app: "Firefox", profile: "/p/work", url: nil),
                       ["-na", "Firefox", "--args", "--profile", "/p/work", "--new-window", "about:newtab"])
    }

    func testTheAppNeverOffersToHandleOtherAppsSignIns() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let plist = try XCTUnwrap(NSDictionary(contentsOf: root.appendingPathComponent("packaging/Info.plist")))
        XCTAssertNotNil(plist["CFBundleURLTypes"])
        XCTAssertNil(plist["ASWebAuthenticationSessionWebBrowserSupportCapabilities"],
                     "macOS would send other apps' sign-in pages here, and Lodestar cannot show one")
    }

    func testOnlyInstalledCopiesCount() {
        XCTAssertTrue(InstalledBrowsers.isInstalled("/Applications/Mullvad Browser.app"))
        XCTAssertTrue(InstalledBrowsers.isInstalled(Paths.userHome.appendingPathComponent("Applications/Tor Browser.app").path))
        XCTAssertTrue(InstalledBrowsers.isInstalled(
            "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
        ), "Safari answers from the cryptex")
        XCTAssertTrue(InstalledBrowsers.isInstalled("/System/Applications/Safari.app"))
        XCTAssertFalse(InstalledBrowsers.isInstalled(
            Paths.userHome.appendingPathComponent("Library/Caches/ms-playwright/chromium-1248/chrome-mac-arm64/Google Chrome for Testing.app").path,
        ))
        XCTAssertFalse(InstalledBrowsers.isInstalled(Paths.userHome.appendingPathComponent(".cache/rod/browser/chromium-1321438/Chromium.app").path))
        XCTAssertFalse(InstalledBrowsers.isInstalled(
            Paths.userHome.appendingPathComponent("Developer/lodestar/dist/lodestar-release-0.39.6-stale.app").path,
        ))
        XCTAssertFalse(InstalledBrowsers.isInstalled("/Applicationsish/Fake.app"), "the folder, not a prefix of its name")
    }
}
