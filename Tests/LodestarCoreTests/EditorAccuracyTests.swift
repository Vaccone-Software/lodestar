@testable import LodestarLanguage
import XCTest

final class EditorAccuracyTests: XCTestCase {
    static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/editor-accuracy.json")

    private func load() throws -> EditorBench.Fixture {
        try JSONDecoder().decode(EditorBench.Fixture.self, from: Data(contentsOf: Self.fixture))
    }

    func testEveryCaseHasItsQuestionsAnswered() throws {
        let fixture = try load()
        XCTAssertGreaterThanOrEqual(fixture.cases.count, 150)
        for item in fixture.cases {
            let asked = Set(EditorBench.questions(item.text))
            for engine in ["standard", "minimal", "full"] {
                XCTAssertEqual(Set(item.answers[engine]?.keys.map(\.self) ?? []), asked,
                               "re-record \(engine): the questions for \"\(item.text)\" changed")
            }
        }
    }

    func testTheStandardEngineHoldsItsAccuracy() throws {
        let score = try EditorBench.score(load().cases, engine: "standard")
        print("editor accuracy · standard · \(score)")
        if ProcessInfo.processInfo.environment["SHOW_MISSES"] != nil {
            score.misses.forEach { print("  missed  \($0)") }
            score.falseMarks.forEach { print("  wrong   \($0)") }
        }
        XCTAssertGreaterThanOrEqual(score.precision, 0.93, "marks that would not fix the slip")
        XCTAssertGreaterThanOrEqual(score.recall, 0.87, "slips the editor let pass")
        XCTAssertLessThanOrEqual(score.falsePerClean, 0.03, "marks on sentences with nothing wrong")
    }

    func testTheMinimalEngineHoldsItsAccuracy() throws {
        let score = try EditorBench.score(load().cases, engine: "minimal")
        print("editor accuracy · minimal · \(score)")
        XCTAssertGreaterThanOrEqual(score.precision, 0.89)
        XCTAssertGreaterThanOrEqual(score.recall, 0.77)
        XCTAssertLessThanOrEqual(score.falsePerClean, 0.06)
    }

    func testTheFullEngineHoldsItsAccuracy() throws {
        let score = try EditorBench.score(load().cases, engine: "full")
        print("editor accuracy · full · \(score)")
        XCTAssertGreaterThanOrEqual(score.precision, 0.94)
        XCTAssertGreaterThanOrEqual(score.recall, 0.88)
        XCTAssertLessThanOrEqual(score.falsePerClean, 0.05)
    }

    func testSpellingAloneHoldsItsAccuracy() throws {
        let score = try EditorBench.score(load().cases, engine: "spelling")
        print("editor accuracy · spelling · \(score)")
        XCTAssertGreaterThanOrEqual(score.precision, 0.90)
        XCTAssertGreaterThanOrEqual(score.recall, 0.50)
        XCTAssertLessThanOrEqual(score.falsePerClean, 0.02)
    }

    func testCasualWritingIsNeverMarked() throws {
        let casual = try load().cases.filter { $0.src == "casual" }
        XCTAssertFalse(casual.isEmpty)
        let score = EditorBench.score(casual, engine: "standard")
        XCTAssertEqual(score.cleanMarks, 0, score.falseMarks.joined(separator: "\n"))
    }

    func testTheHandWrittenSlipsAreCaught() throws {
        let hand = try load().cases.filter { $0.src == "hand" }
        let score = EditorBench.score(hand, engine: "standard")
        print("editor accuracy · hand-written slips · \(score)")
        XCTAssertGreaterThanOrEqual(score.recall, 0.85, score.misses.joined(separator: "\n"))
    }
}
