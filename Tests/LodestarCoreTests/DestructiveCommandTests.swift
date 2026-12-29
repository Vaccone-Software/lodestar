import LodestarConfig
import XCTest

final class DestructiveCommandTests: XCTestCase {
    private func verdict(_ line: String) -> DestructiveCommand.Verdict {
        DestructiveCommand.verdict(on: line.split(separator: " ").map(String.init))
    }

    func testTheDocumentedFormsProceed() {
        for line in ["observations clear", "observations clear --habits", "observations clear --logbook",
                     "observations clear --health", "clipboard clear", "reset-config", "uninstall",
                     "uninstall --dry-run", "uninstall --purge --dry-run"]
        {
            XCTAssertEqual(verdict(line), .proceed, line)
        }
    }

    func testAMistypedOptionErasesNothing() {
        for line in ["observations clear --heath", "clipboard clear --dry-run", "reset-config --dry-run", "uninstall --dryrun",
                     "uninstall --purge now"]
        {
            guard case .refused = verdict(line) else { XCTFail(line); continue }
        }
        XCTAssertEqual(verdict("uninstall --dryrun"),
                       .refused("uninstall does not take --dryrun, only --dry-run or --purge"))
    }

    func testAskingForHelpErasesNothing() {
        for line in ["uninstall --help", "observations clear -h", "clipboard clear help", "help reset-config"] {
            XCTAssertEqual(verdict(line), .help, line)
        }
    }

    func testEverythingElseIsNotItsBusiness() {
        for line in ["", "observations", "observations engine", "clipboard", "apps --anything", "-NSShowNonLocalizedStrings YES"] {
            XCTAssertEqual(verdict(line), .proceed, line)
        }
    }
}
