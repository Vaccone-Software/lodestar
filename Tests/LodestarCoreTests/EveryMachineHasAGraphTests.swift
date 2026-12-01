import Foundation
import XCTest

/// No declared state machine lands without a test that explores its graph.
///
/// A machine is any type in Sources that declares
/// `static func transition(from` (a Lifecycle, or a pure machine; `from`
/// may wrap to the next line), or that is handed to
/// `StateMachine(SomeType.self`. Lines inside `//` and `///` comments are
/// not read.
///
/// The rule a test must meet, one marker per machine:
///
///     func testTheGraph...() {
///         // graph: SomeType
///         let graph = StateGraph.explore(...)
///         ...
///     }
///
/// The comment `// graph: SomeType` names the machine, alone on its line,
/// inside a function whose name begins with `test` and whose own body
/// calls `explore(` in code (not in a comment). One test may carry several
/// markers. A marker that names no machine fails too, so a rename cannot
/// leave one behind.
///
/// A grep, not a parser: the type is the nearest declaration above the
/// function, less indented than it, and a function's body is found by
/// counting braces outside comments and string literals.
final class EveryMachineHasAGraphTests: XCTestCase {
    typealias File = (path: String, text: String)

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func swiftFiles(in folder: String) throws -> [File] {
        let base = Self.root.appendingPathComponent(folder, isDirectory: true)
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return try walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map {
            ($0.path, try String(contentsOf: $0, encoding: .utf8))
        }
    }

    // MARK: - Reading

    private static func regex(_ pattern: String) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern) } catch { preconditionFailure("\(pattern): \(error)") }
    }

    private static let declaration = regex(
        #"^(\s*)(?:@\w+\s+)*(?:(?:public|internal|private|fileprivate|final|indirect)\s+)*(?:enum|struct|class|actor|extension)\s+([A-Za-z_][\w.]*)"#)
    private static let transition = regex(#"^(\s*).*\bstatic\s+func\s+transition\s*\(\s*from\b"#)
    private static let handed = regex(#"\bStateMachine\s*\(\s*([A-Za-z_][\w.]*)\.self"#)
    private static let function = regex(#"\bfunc\s+([A-Za-z_]\w*)"#)
    private static let marker = regex(#"^\s*//\s*graph:\s*([A-Za-z_]\w*)\s*$"#)

    private static func groups(_ regex: NSRegularExpression, in line: String) -> [String]? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = regex.firstMatch(in: line, range: range) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: line).map { String(line[$0]) } ?? ""
        }
    }

    /// The line as code: a `//` comment cut off, and the text of string
    /// literals blanked, so neither a comment nor a string counts as code
    /// or as a brace. (Block comments and multi-line strings are not
    /// handled; nothing here needs them.)
    static func code(_ line: String) -> String {
        var out = ""
        var inString = false
        var escaped = false
        var previous: Character?
        for character in line {
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                out.append(character == "\"" ? character : " ")
            } else {
                if character == "/", previous == "/" {
                    out.removeLast()
                    break
                }
                if character == "\"" { inString = true }
                out.append(character)
            }
            previous = character
        }
        return out
    }

    /// The file's lines with the inside of every multi-line string literal
    /// blanked: a made-up file in a test is not code, nor a marker.
    static func lines(_ text: String) -> [String] {
        var inLiteral = false
        return text.components(separatedBy: "\n").map { line in
            let fences = line.components(separatedBy: "\"\"\"").count - 1
            defer { if fences % 2 == 1 { inLiteral.toggle() } }
            return inLiteral ? "" : line
        }
    }

    private static func lastName(_ dotted: String) -> String {
        dotted.components(separatedBy: ".").last ?? dotted
    }

    /// Every machine's type name, with where it was found.
    static func machines(in files: [File]) -> [String: String] {
        var found: [String: String] = [:]
        for file in files {
            let lines = Self.lines(file.text).map(code)
            var enclosing: [(indent: Int, name: String)] = []
            for (number, line) in lines.enumerated() where line.contains(where: { !$0.isWhitespace }) {
                let place = "\((file.path as NSString).lastPathComponent):\(number + 1)"
                if let parts = groups(declaration, in: line) {
                    let indent = parts[0].count
                    enclosing.removeAll { $0.indent >= indent }
                    enclosing.append((indent, lastName(parts[1])))
                }
                // `from` may wrap: the line is read with the next one.
                if line.contains("transition") {
                    let joined = number + 1 < lines.count ? line + " " + lines[number + 1] : line
                    if let parts = groups(transition, in: joined),
                       let owner = enclosing.last(where: { $0.indent < parts[0].count }) {
                        found[owner.name] = place
                    }
                }
                if let parts = groups(handed, in: line) { found[lastName(parts[0])] = place }
            }
        }
        return found
    }

    /// The machines the files' markers vouch for (a marker inside a `test`
    /// function whose body calls `explore(` in code), and the markers that
    /// are not so placed.
    static func explored(in files: [File]) -> (vouched: Set<String>, misplaced: [String]) {
        var vouched: Set<String> = []
        var misplaced: [String] = []
        for file in files where file.text.contains("graph:") {
            let raw = Self.lines(file.text)
            let lines = raw.map(code)
            // Each function's name and the lines its body spans, by one pass
            // over the braces.
            var bodies: [(name: String, lines: ClosedRange<Int>)] = []
            var open: [(name: String, start: Int, depth: Int)] = []
            var pending: (name: String, start: Int)?
            var depth = 0
            for (index, line) in lines.enumerated() {
                if let name = groups(function, in: line)?.first { pending = (name, index) }
                for character in line {
                    if character == "{" {
                        if let function = pending {
                            open.append((function.name, function.start, depth))
                            pending = nil
                        }
                        depth += 1
                    } else if character == "}" {
                        depth -= 1
                        if let last = open.last, last.depth == depth {
                            open.removeLast()
                            bodies.append((last.name, last.start...index))
                        }
                    }
                }
            }
            for (number, line) in raw.enumerated() {
                guard let name = groups(marker, in: line)?.first else { continue }
                let place = "\((file.path as NSString).lastPathComponent):\(number + 1)"
                let innermost = bodies.filter { $0.lines.contains(number) }.min { $0.lines.count < $1.lines.count }
                guard let body = innermost, body.name.hasPrefix("test"),
                      body.lines.contains(where: { lines[$0].contains("explore(") }) else {
                    misplaced.append("\(name) (\(place))")
                    continue
                }
                vouched.insert(name)
            }
        }
        return (vouched, misplaced)
    }

    // MARK: - The rule

    func testEveryDeclaredMachineHasATestThatExploresItsGraph() throws {
        let machines = Self.machines(in: try swiftFiles(in: "Sources"))
        XCTAssertGreaterThanOrEqual(machines.count, 4, "the search found \(machines.keys.sorted()): it is looking in the wrong place")
        let (vouched, misplaced) = Self.explored(in: try swiftFiles(in: "Tests"))
        for (name, place) in machines.sorted(by: { $0.key < $1.key }) where !vouched.contains(name) {
            XCTFail("\(name) (\(place)) is a state machine with no test that explores its graph: write a test function "
                + "that calls StateGraph.explore and put `// graph: \(name)` on a line of its own inside it")
        }
        XCTAssertEqual(misplaced, [], "a `// graph:` marker sits outside a test function that calls explore(")
        XCTAssertEqual(vouched.subtracting(machines.keys).sorted(), [], "a `// graph:` marker names no machine in Sources")
    }

    // MARK: - The search itself, on made-up files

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
        enum Wrapped {
            static func transition(
                from state: Int, on event: Int
            ) -> Transition<Int, Int> { .stay }
        }
        final class Host {
            lazy var machine = StateMachine(Module.Handed.self, initial: .init()) { _ in }
            func transition(from: Int) {}
        }
        """
        XCTAssertEqual(Set(Self.machines(in: [("Made.swift", text)]).keys), ["Inner", "Pure", "Wrapped", "Handed"])
    }

    func testTheSearchReadsNoComment() {
        let text = """
        /// Like `static func transition(from state:on:)` in a Lifecycle.
        enum Documented {
            // static func transition(from state: Int, on event: Int)
            let made = 1 // StateMachine(Commented.self, initial: 0)
            let said = "StateMachine(Quoted.self"
        }
        """
        XCTAssertEqual(Self.machines(in: [("Made.swift", text)]), [:])
    }

    func testOnlyAMarkerInATestThatExploresVouches() {
        let text = """
        final class MadeTests: XCTestCase {
            func testExplored() {
                // graph: Good
                let graph = StateGraph.explore(from: 0, events: [1]) { _, _ in .stay }
                XCTAssertTrue(graph.isComplete)
            }
            func testNeverExplored() {
                // graph: Unexplored
                XCTAssertEqual(Unexplored.transition(from: 0, on: 1), .stay)
            }
            func testExploredOnlyInAComment() {
                // graph: Commented
                // let graph = StateGraph.explore(from: 0, events: [1]) { _, _ in .stay }
                let said = "explore("
            }
            private func helper() {
                // graph: Helped
                _ = StateGraph.explore(from: 0, events: [1]) { _, _ in .stay }
            }
        }
        // graph: Outside
        """
        let (vouched, misplaced) = Self.explored(in: [("MadeTests.swift", text)])
        XCTAssertEqual(vouched, ["Good"])
        XCTAssertEqual(Set(misplaced.map { $0.components(separatedBy: " ").first ?? $0 }),
                       ["Unexplored", "Commented", "Helped", "Outside"])
    }
}
