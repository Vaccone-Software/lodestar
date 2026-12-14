@testable import lodestar
@testable import LodestarCore
@testable import LodestarNavigator
import XCTest

final class InstalledBrowsersTests: XCTestCase {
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
