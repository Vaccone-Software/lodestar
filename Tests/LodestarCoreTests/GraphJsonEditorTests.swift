@testable import LodestarConfig
import XCTest

final class GraphJsonEditorTests: XCTestCase {
    private let base: [String: ConfigValue] = [
        "version": .string("0.9.10"),
        "graph": .table([
            "b": .table(["x": .string("brave:xonar")]),
            "g": .string("Ghostty"),
        ]),
    ]

    func testAddsALeafAndABranch() throws {
        let one = try GraphJsonEditor.addingPath(["s"], target: "Slack", in: base)
        XCTAssertEqual(one["graph"]?.table?["s"], .string("Slack"))
        let two = try GraphJsonEditor.addingPath(["e", "o"], target: "Microsoft Outlook", in: one)
        XCTAssertEqual(two["graph"]?.table?["e"]?.table?["o"], .string("Microsoft Outlook"))
        XCTAssertEqual(two["version"], .string("0.9.10"))
    }

    func testAddsIntoAnExistingBranchCaseInsensitively() throws {
        let out = try GraphJsonEditor.addingPath(["B", "G"], target: "brave:google", in: base)
        XCTAssertEqual(out["graph"]?.table?["b"]?.table?["g"], .string("brave:google"))
        XCTAssertEqual(out["graph"]?.table?["b"]?.table?["x"], .string("brave:xonar"))
    }

    func testRefusesTakenAndBlockedPaths() {
        XCTAssertThrowsError(try GraphJsonEditor.addingPath(["g"], target: "Ghostty", in: base)) {
            XCTAssertEqual($0 as? GraphJsonEditor.EditError, .taken("g"))
        }
        XCTAssertThrowsError(try GraphJsonEditor.addingPath(["g", "h"], target: "Anything", in: base)) {
            XCTAssertEqual($0 as? GraphJsonEditor.EditError, .blockedByLeaf("g"))
        }
    }

    func testWorksFromNoGraphSectionAtAll() throws {
        let out = try GraphJsonEditor.addingPath(["s"], target: "Slack", in: ["version": .string("0.9.10")])
        XCTAssertEqual(out["graph"]?.table?["s"], .string("Slack"))
    }

    func testDeletesALeafAndPrunesTheBranch() throws {
        let out = try GraphJsonEditor.deletingPath(["b", "x"], in: base)
        XCTAssertNil(out["graph"]?.table?["b"])
        XCTAssertEqual(out["graph"]?.table?["g"], .string("Ghostty"))
    }

    func testDeleteRefusesMissingPathsAndBranches() {
        XCTAssertThrowsError(try GraphJsonEditor.deletingPath(["q"], in: base)) {
            XCTAssertEqual($0 as? GraphJsonEditor.EditError, .missing("q"))
        }
        XCTAssertThrowsError(try GraphJsonEditor.deletingPath(["b"], in: base))
    }

    func testSugarKeysElsewhereSurviveEdits() throws {
        var tree = base
        tree["graph"] = .table(["eo": .string("Microsoft Outlook")])
        let out = try GraphJsonEditor.addingPath(["s"], target: "Slack", in: tree)
        XCTAssertEqual(out["graph"]?.table?["eo"], .string("Microsoft Outlook"))
        XCTAssertEqual(out["graph"]?.table?["s"], .string("Slack"))
    }

    func testAddThenDeleteRestoresTheTree() throws {
        let added = try GraphJsonEditor.addingPath(["v", "z"], target: "Zoom", in: base)
        let restored = try GraphJsonEditor.deletingPath(["v", "z"], in: added)
        XCTAssertEqual(restored["graph"], base["graph"])
    }

    func testDeletesASugarChain() throws {
        var tree = base
        tree["graph"] = .table(["eo": .string("Microsoft Outlook"), "g": .string("Ghostty")])
        let out = try GraphJsonEditor.deletingPath(["e", "o"], in: tree)
        XCTAssertNil(out["graph"]?.table?["eo"])
        XCTAssertEqual(out["graph"]?.table?["g"], .string("Ghostty"), "neighbours are untouched")
    }

    func testDeletesSugarNestedUnderABranch() throws {
        var tree = base
        tree["graph"] = .table(["w": .table(["gg": .string("Slack")])])
        let out = try GraphJsonEditor.deletingPath(["w", "g", "g"], in: tree)
        XCTAssertNil(out["graph"]?.table?["w"], "the emptied branch is pruned")
    }

    func testSugarDeletionIsCaseInsensitiveAndStillRefusesMisses() throws {
        var tree = base
        tree["graph"] = .table(["EO": .string("Microsoft Outlook")])
        let out = try GraphJsonEditor.deletingPath(["e", "o"], in: tree)
        XCTAssertEqual(out["graph"]?.table?.isEmpty, true)

        XCTAssertThrowsError(try GraphJsonEditor.deletingPath(["e", "p"], in: tree))
    }

    func testDeadNestingDoesNotHideLiveSugar() throws {
        var tree = base
        tree["graph"] = .table([
            "e": .table(["o": .table([:])]),
            "eo": .string("Microsoft Outlook"),
        ])
        let out = try GraphJsonEditor.deletingPath(["e", "o"], in: tree)
        XCTAssertNil(out["graph"]?.table?["eo"], "the reachable binding is the one removed")
    }

    func testNeitherSpellingPresentStillReportsMissing() {
        var tree = base
        tree["graph"] = .table(["e": .table(["z": .string("Zoom")])])
        XCTAssertThrowsError(try GraphJsonEditor.deletingPath(["e", "o"], in: tree))
    }

    func testNestedSpellingWinsOverSugarWhenBothExist() throws {
        var tree = base
        tree["graph"] = .table([
            "e": .table(["o": .string("Nested")]),
            "eo": .string("Sugar"),
        ])
        let out = try GraphJsonEditor.deletingPath(["e", "o"], in: tree)
        XCTAssertNil(out["graph"]?.table?["e"], "the live nested binding goes")
        XCTAssertEqual(out["graph"]?.table?["eo"], .string("Sugar"), "the shadowed sugar stays")
    }

    func testPlacingTakesTheLetterFromItsAppAndTheAppFromItsLetter() throws {
        let out = try GraphJsonEditor.placing(["g"], target: "brave:xonar", freeing: [["b", "x"], ["g"]], in: base)
        XCTAssertEqual(out["graph"]?.table?["g"], .string("brave:xonar"))
        XCTAssertNil(out["graph"]?.table?["b"], "the old letters are free")
        XCTAssertEqual(out["version"], .string("0.9.10"))
    }

    func testPlacingFreesTheSameLettersOnce() throws {
        let out = try GraphJsonEditor.placing(["g"], target: "Mail", freeing: [["g"], ["g"]], in: base)
        XCTAssertEqual(out["graph"]?.table?["g"], .string("Mail"))
    }

    func testALetterThatLeadsFurtherCannotBeAnAppItself() {
        let graph = GraphNode()
        let branch = GraphNode()
        let leaf = GraphNode()
        leaf.target = .app("Outlook")
        branch.children["o"] = leaf
        graph.children["e"] = branch
        XCTAssertEqual(graph.placeProblem(["e"]), "[e] leads to more letters, so add one")
        XCTAssertEqual(graph.placeProblem(["e", "o", "x"]), "[e][o] opens Outlook, so nothing can follow it")
        XCTAssertNil(graph.placeProblem(["e", "o"]), "a taken letter can be given to another app")
        XCTAssertNil(graph.placeProblem(["q"]))
        XCTAssertNil(graph.placeProblem([]))
    }
}
