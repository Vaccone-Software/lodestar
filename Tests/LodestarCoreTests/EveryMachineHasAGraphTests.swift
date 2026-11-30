import Foundation
import XCTest

/// No declared state machine lands without a test that explores its graph.
///
/// A machine is any type in Sources that declares
/// `static func transition(from` (a Lifecycle, or a pure machine), or that
/// is handed to `StateMachine(SomeType.self`. Each must be named by some
/// file in Tests that also calls `StateGraph` or `.explore(`. A grep, not a
/// parser: the type is the nearest declaration above the function, less
/// indented than it.
final class EveryMachineHasAGraphTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func swiftFiles(in folder: String) throws -> [(path: String, text: String)] {
        let base = Self.root.appendingPathComponent(folder, isDirectory: true)
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return try walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map {
            ($0.path, try String(contentsOf: $0, encoding: .utf8))
        }
    }

    private static let declaration = try! NSRegularExpression(
        pattern: #"^(\s*)(?:@\w+\s+)*(?:(?:public|internal|private|fileprivate|final|indirect)\s+)*(?:enum|struct|class|actor|extension)\s+([A-Za-z_][\w.]*)"#)
    private static let transition = try! NSRegularExpression(pattern: #"^(\s*).*\bstatic\s+func\s+transition\s*\(\s*from\b"#)
    private static let handed = try! NSRegularExpression(pattern: #"\bStateMachine\s*\(\s*([A-Za-z_][\w.]*)\.self"#)

    private static func groups(_ regex: NSRegularExpression, in line: String) -> [String]? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = regex.firstMatch(in: line, range: range) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: line).map { String(line[$0]) } ?? ""
        }
    }

    /// Every machine's type name, with where it was found.
    static func machines(in files: [(path: String, text: String)]) -> [String: String] {
        var found: [String: String] = [:]
        for file in files {
            let lines = file.text.components(separatedBy: "\n")
            var enclosing: [(indent: Int, name: String)] = []
            for (number, line) in lines.enumerated() where line.contains(where: { $0 != " " }) {
                guard ["enum ", "struct ", "class ", "actor ", "extension ", "transition", "StateMachine"]
                    .contains(where: line.contains) else { continue }
                let place = "\((file.path as NSString).lastPathComponent):\(number + 1)"
                if let parts = groups(declaration, in: line) {
                    let indent = parts[0].count
                    enclosing.removeAll { $0.indent >= indent }
                    enclosing.append((indent, parts[1].components(separatedBy: ".").last ?? parts[1]))
                }
                if let parts = groups(transition, in: line) {
                    let indent = parts[0].count
                    if let owner = enclosing.last(where: { $0.indent < indent }) { found[owner.name] = place }
                }
                if let parts = groups(handed, in: line), let name = parts[0].components(separatedBy: ".").last {
                    found[name] = place
                }
            }
        }
        return found
    }

    func testEveryDeclaredMachineHasATestThatExploresItsGraph() throws {
        let machines = Self.machines(in: try swiftFiles(in: "Sources"))
        XCTAssertGreaterThanOrEqual(machines.count, 4, "the search found \(machines.keys.sorted()): it is looking in the wrong place")
        let graphTests = try swiftFiles(in: "Tests").map(\.text).filter {
            $0.contains("StateGraph") || $0.contains(".explore(")
        }
        for (name, place) in machines.sorted(by: { $0.key < $1.key }) {
            let word = try NSRegularExpression(pattern: "\\b\(NSRegularExpression.escapedPattern(for: name))\\b")
            let covered = graphTests.contains { text in
                word.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            }
            XCTAssertTrue(covered, "\(name) (\(place)) is a state machine with no test that explores its graph: "
                + "add one that calls StateGraph.explore (see ReleaseLifecycleTests)")
        }
    }

    /// The search itself, on a made-up file: a nested Lifecycle, a pure
    /// machine, and a type handed to a StateMachine.
    func testTheSearchFindsEachKindOfMachine() {
        let text = """
        enum Outer {
            enum Inner: Lifecycle {
                static func transition(from state: State, on event: Event) -> Step { .ignore }
            }
        }
        public struct Pure {
            public static func transition(from state: Int, on event: Int) -> Transition<Int, Int> { .stay }
        }
        final class Host {
            lazy var machine = StateMachine(Module.Handed.self, initial: .init()) { _ in }
            func transition(from: Int) {}
        }
        """
        XCTAssertEqual(Set(Self.machines(in: [("Made.swift", text)]).keys), ["Inner", "Pure", "Handed"])
    }
}
