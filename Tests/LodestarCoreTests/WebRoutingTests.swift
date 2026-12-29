@testable import LodestarCore
import XCTest

final class WebRoutingTests: XCTestCase {
    func testDomainDetection() {
        XCTAssertTrue(WebRouting.isDomainLike("youtube.com"))
        XCTAssertTrue(WebRouting.isDomainLike("linear.app/acme/board"))
        XCTAssertTrue(WebRouting.isDomainLike("https://anything"))
        XCTAssertFalse(WebRouting.isDomainLike("how to tile windows"))
        XCTAssertFalse(WebRouting.isDomainLike("youtube"))
        XCTAssertFalse(WebRouting.isDomainLike(".com"))
        XCTAssertFalse(WebRouting.isDomainLike(""))
    }

    func testDevServersAreDestinationsNotSearches() {
        XCTAssertTrue(WebRouting.isDomainLike("localhost:3000"))
        XCTAssertTrue(WebRouting.isDomainLike("localhost"))
        XCTAssertTrue(WebRouting.isDomainLike("localhost:5173/login"))
        XCTAssertTrue(WebRouting.isDomainLike("box.local"))
        XCTAssertTrue(WebRouting.isDomainLike("192.168.1.5:8080"))
        XCTAssertTrue(WebRouting.isDomainLike("api:8000"))
        XCTAssertFalse(WebRouting.isDomainLike("localhosts"))
        XCTAssertFalse(WebRouting.isDomainLike("time:now"))
    }

    func testNormalize() {
        XCTAssertEqual(WebRouting.normalize("youtube.com"), "https://youtube.com")
        XCTAssertEqual(WebRouting.normalize("http://a.b"), "http://a.b")
        XCTAssertEqual(WebRouting.normalize("  x.dev  "), "https://x.dev")
    }

    func testNormalizeKeepsDevServersOnHTTP() {
        XCTAssertEqual(WebRouting.normalize("localhost:3000"), "http://localhost:3000")
        XCTAssertEqual(WebRouting.normalize("127.0.0.1:8000/x"), "http://127.0.0.1:8000/x")
        XCTAssertEqual(WebRouting.normalize("box.local"), "http://box.local")
        XCTAssertEqual(WebRouting.normalize("app.test/login"), "http://app.test/login")
        XCTAssertEqual(WebRouting.normalize("192.168.1.5"), "http://192.168.1.5")
        XCTAssertEqual(WebRouting.normalize("10.0.0.9:3000"), "http://10.0.0.9:3000")
        XCTAssertEqual(WebRouting.normalize("api:8000"), "http://api:8000")
        XCTAssertEqual(WebRouting.normalize("8.8.8.8"), "https://8.8.8.8")
        XCTAssertEqual(WebRouting.normalize("acme.dev:8443"), "https://acme.dev:8443")
        XCTAssertEqual(WebRouting.normalize("db.internal"), "https://db.internal")
        XCTAssertEqual(WebRouting.normalize("172.32.0.1"), "https://172.32.0.1")
        XCTAssertEqual(WebRouting.normalize("https://localhost:3000"), "https://localhost:3000")
    }

    func testRouteLongestMatchWins() {
        let routes = ["youtube": "google", "music.youtube": "personal", "acme": "work"]
        XCTAssertEqual(WebRouting.route("youtube.com", routes: routes), "google")
        XCTAssertEqual(WebRouting.route("music.youtube.com", routes: routes), "personal")
        XCTAssertEqual(WebRouting.route("app.acme.dev/walks", routes: routes), "work")
        XCTAssertNil(WebRouting.route("stripe.com", routes: routes))
    }

    func testRouteIsCaseInsensitive() {
        XCTAssertEqual(WebRouting.route("YouTube.com", routes: ["youtube": "google"]), "google")
    }

    func testSearchURL() {
        XCTAssertEqual(
            WebRouting.searchURL(template: "https://g.co/search?q=%s", query: "hello world"),
            "https://g.co/search?q=hello%20world",
        )
        XCTAssertEqual(
            WebRouting.searchURL(template: "https://g.co/s?q=", query: "a"),
            "https://g.co/s?q=a",
        )
    }

    func testSearchURLEncodesFormMeaningfulCharacters() {
        XCTAssertEqual(
            WebRouting.searchURL(template: "https://g.co/s?q=%s", query: "c++"),
            "https://g.co/s?q=c%2B%2B",
        )
        XCTAssertEqual(
            WebRouting.searchURL(template: "https://g.co/s?q=%s", query: "a&b"),
            "https://g.co/s?q=a%26b",
        )
    }

    func testAPatternWithADotMatchesASiteAndNotTheEndOfAnother() {
        let routes = ["x.com": "work"]
        for ours in ["x.com", "https://x.com/home", "mobile.x.com", "https://mobile.x.com:443/a", "HTTPS://X.com?q=1"] {
            XCTAssertEqual(WebRouting.route(ours, routes: routes), "work", ours)
        }
        for other in ["netflix.com", "https://www.netflix.com/browse", "https://example.com/?next=x.com",
                      "https://example.com/x.com", "x.comcast.net", "https://xx.com"]
        {
            XCTAssertNil(WebRouting.route(other, routes: routes), other)
        }
    }

    func testAPatternWithADotMayCarryAPathASchemeAPortOrALeadingDot() {
        XCTAssertEqual(WebRouting.route("https://github.com/acme/repo", routes: ["github.com/acme": "work"]), "work")
        XCTAssertNil(WebRouting.route("https://github.com/other", routes: ["github.com/acme": "work"]))
        XCTAssertEqual(WebRouting.route("https://docs.acme.io/a", routes: ["https://docs.acme.io": "work"]), "work")
        XCTAssertEqual(WebRouting.route("app.acme.dev:8443/x", routes: ["acme.dev:8443": "work"]), "work")
        XCTAssertEqual(WebRouting.route("eu.acme.io", routes: [".acme.io": "work"]), "work")
        XCTAssertEqual(WebRouting.route("https://mail.google.co.uk", routes: ["mail.google.": "work"]), "work")
    }

    func testASavedLinkIsRoutedBySiteAndByNameAlike() {
        let routes = ["x.com": "work", "films": "home"]
        XCTAssertNil(WebRouting.route("nf netflix.com", routes: routes))
        XCTAssertNil(WebRouting.route("nf https://www.netflix.com", routes: routes))
        XCTAssertEqual(WebRouting.route("feed https://x.com/home", routes: routes), "work")
        XCTAssertEqual(WebRouting.route("films netflix.com", routes: routes), "home")
    }

    func testAUserInTheAddressIsNotItsSiteAndAPatternStartingWithASlashIsAPath() {
        XCTAssertEqual(WebRouting.route("https://bob@x.com/a", routes: ["x.com": "work"]), "work")
        XCTAssertNil(WebRouting.route("https://x.com@example.org/a", routes: ["x.com": "work"]))
        XCTAssertEqual(WebRouting.route("https://a.com/files/report.pdf", routes: ["/report.pdf": "work"]), "work")
    }

    func testAPatternWithoutADotStillMatchesAnywhere() {
        XCTAssertEqual(WebRouting.route("https://example.com/acme/x", routes: ["acme": "work"]), "work")
        XCTAssertEqual(WebRouting.route("how to acme", routes: ["acme": "work"]), "work")
    }
}
