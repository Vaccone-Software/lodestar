import Foundation
import XCTest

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
            try ($0.path, String(contentsOf: $0, encoding: .utf8))
        }
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern) } catch { preconditionFailure("\(pattern): \(error)") }
    }

    private static let declaration = regex(
        #"^(\s*)(?:@\w+\s+)*(?:(?:public|package|open|internal|private|fileprivate|final|indirect)\s+)*(enum|struct|class|actor|extension)\s+([A-Za-z_][\w.]*)(.*)$"#,
    )
    private static let lifecycle = regex(#"^\s*(?:<[^{]*?>)?\s*:[^{]*\bLifecycle\b"#)
    private static let transition = regex(#"^(\s*).*\bstatic\s+func\s+transition\s*(?:<[^()]*>)?\s*\("#)
    private static let alias = regex(#"^\s*((?:private|fileprivate)\s+)?.*\btypealias\s+([A-Za-z_]\w*)\s*(?:<[^=]*>)?\s*=\s*StateMachine\b"#)
    private static let handedType = regex(#"^\s*([A-Za-z_][\w.]*?)(?:<[^()]*?>)?\.self\b"#)
    private static let namedTransition = regex(#"\b([A-Za-z_][\w.]*)\.transition\b"#)
    private static let function = regex(#"\bfunc\s+([A-Za-z_]\w*)"#)
    private static let marker = regex(#"^\s*//\s*graph:\s*([A-Za-z_][\w.]*)\s*$"#)

    private static func groups(_ regex: NSRegularExpression, in line: String) -> [String]? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = regex.firstMatch(in: line, range: range) else { return nil }
        return (1 ..< match.numberOfRanges).map { index in
            Range(match.range(at: index), in: line).map { String(line[$0]) } ?? ""
        }
    }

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
                if character == "\"" {
                    inString = true
                }
                out.append(character)
            }
            previous = character
        }
        return out
    }

    static func lines(_ text: String) -> [String] {
        var inLiteral = false
        return text.components(separatedBy: "\n").map { line in
            let fences = line.components(separatedBy: "\"\"\"").count - 1
            defer {
                if fences % 2 == 1 {
                    inLiteral.toggle()
                }
            }
            return inLiteral ? "" : line
        }
    }

    private static func place(_ file: File, _ line: Int) -> String {
        "\((file.path as NSString).lastPathComponent):\(line + 1)"
    }

    private static func call(in text: [Character], from open: Int) -> String {
        var depth = 0
        var index = open
        var end = text.count
        while index < text.count {
            if text[index] == "(" {
                depth += 1
            }
            if text[index] == ")" {
                depth -= 1
                if depth == 0 {
                    end = index + 1; break
                }
            }
            index += 1
        }
        var after = end
        while after < text.count, text[after].isWhitespace {
            after += 1
        }
        if after < text.count, text[after] == "{" {
            depth = 0
            index = after
            while index < text.count {
                if text[index] == "{" {
                    depth += 1
                }
                if text[index] == "}" {
                    depth -= 1
                    if depth == 0 {
                        end = index + 1; break
                    }
                }
                index += 1
            }
        }
        return String(text[open ..< min(end, text.count)])
    }

    static func scan(_ files: [File]) -> (machines: [String: String], unnamed: [String]) {
        var found: [String: String] = [:]
        var unnamed: [String] = []
        let coded = files.map { ($0, Self.lines($0.text).map(code)) }
        var shared: Set = ["StateMachine"]
        var own: [String: Set<String>] = [:]
        for (file, lines) in coded {
            for line in lines where line.contains("typealias") {
                guard let parts = groups(alias, in: line) else { continue }
                if parts[0].isEmpty {
                    shared.insert(parts[1])
                } else {
                    own[file.path, default: []].insert(parts[1])
                }
            }
        }
        for (file, lines) in coded {
            let makers = shared.union(own[file.path] ?? [])
            let maker = regex("\\b(?:\(makers.sorted().joined(separator: "|")))\\s*(?:<[^()]*>)?\\s*\\(")
            var enclosing: [(indent: Int, name: String)] = []
            for (number, line) in lines.enumerated() where line.contains(where: { !$0.isWhitespace }) {
                if let parts = groups(declaration, in: line) {
                    let indent = parts[0].count
                    enclosing.removeAll { $0.indent >= indent }
                    let outer = parts[1] == "extension" ? nil : enclosing.last?.name
                    let name = outer.map { "\($0).\(parts[2])" } ?? parts[2]
                    enclosing.append((indent, name))
                    if groups(lifecycle, in: parts[3]) != nil {
                        found[name] = place(file, number)
                    }
                }
                if line.contains("transition"), let parts = groups(transition, in: line),
                   let owner = enclosing.last(where: { $0.indent < parts[0].count })
                {
                    found[owner.name] = place(file, number)
                }
            }
            let characters = Array(lines.joined(separator: "\n"))
            var lineStart = 0
            for (number, line) in lines.enumerated() {
                defer { lineStart += line.count + 1 }
                guard makers.contains(where: { line.contains($0) }) else { continue }
                for match in maker.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    guard let range = Range(match.range, in: line) else { continue }
                    let open = lineStart + line.distance(from: line.startIndex, to: range.upperBound) - 1
                    let call = Self.call(in: characters, from: open)
                    if let type = groups(handedType, in: String(call.dropFirst()))?.first {
                        found[type] = place(file, number)
                    } else if let type = groups(namedTransition, in: call)?.first {
                        found[type] = place(file, number)
                    } else {
                        unnamed.append(place(file, number))
                    }
                }
            }
        }
        let names = Array(found.keys)
        for name in names where names.contains(where: { $0.hasSuffix("." + name) }) {
            found[name] = nil
        }
        return (found, unnamed)
    }

    static func machines(in files: [File]) -> [String: String] {
        scan(files).machines
    }

    static func unnamed(in files: [File]) -> [String] {
        scan(files).unnamed
    }

    static func vouchedFor(_ marker: String, among machines: [String]) -> [String] {
        machines.filter { $0 == marker || $0.hasSuffix("." + marker) }.sorted()
    }

    static func explored(in files: [File]) -> (vouched: Set<String>, misplaced: [String]) {
        var vouched: Set<String> = []
        var misplaced: [String] = []
        for file in files where file.text.contains("graph:") {
            let raw = Self.lines(file.text)
            let lines = raw.map(code)
            var bodies: [(name: String, lines: ClosedRange<Int>)] = []
            var open: [(name: String, start: Int, depth: Int)] = []
            var pending: (name: String, start: Int)?
            var depth = 0
            for (index, line) in lines.enumerated() {
                if let name = groups(function, in: line)?.first {
                    pending = (name, index)
                }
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
                            bodies.append((last.name, last.start ... index))
                        }
                    }
                }
            }
            for (number, line) in raw.enumerated() {
                guard let name = groups(marker, in: line)?.first else { continue }
                let place = "\((file.path as NSString).lastPathComponent):\(number + 1)"
                let innermost = bodies.filter { $0.lines.contains(number) }.min { $0.lines.count < $1.lines.count }
                guard let body = innermost, body.name.hasPrefix("test"),
                      body.lines.contains(where: { lines[$0].contains("explore(") })
                else {
                    misplaced.append("\(name) (\(place))")
                    continue
                }
                vouched.insert(name)
            }
        }
        return (vouched, misplaced)
    }

    func testEveryDeclaredMachineHasATestThatExploresItsGraph() throws {
        let (machines, unnamed) = try Self.scan(swiftFiles(in: "Sources"))
        XCTAssertGreaterThanOrEqual(machines.count, 4, "the search found \(machines.keys.sorted()): it is looking in the wrong place")
        for place in unnamed {
            XCTFail("\(place) builds a StateMachine from a closure that names no type's transition: declare "
                + "`static func transition(from:on:)` on a type, pass `transition: ThatType.transition`, and explore it")
        }
        let (markers, misplaced) = try Self.explored(in: swiftFiles(in: "Tests"))
        var vouched: Set<String> = []
        for marker in markers.sorted() {
            let named = Self.vouchedFor(marker, among: Array(machines.keys))
            if named.isEmpty {
                XCTFail("`// graph: \(marker)` names no machine in Sources")
            }
            if named.count > 1 {
                XCTFail("`// graph: \(marker)` could be any of \(named): write it in full")
            }
            if named.count == 1 {
                vouched.formUnion(named)
            }
        }
        for (name, place) in machines.sorted(by: { $0.key < $1.key }) where !vouched.contains(name) {
            XCTFail("\(name) (\(place)) is a state machine with no test that explores its graph: write a test function "
                + "that calls StateGraph.explore and put `// graph: \(name)` on a line of its own inside it")
        }
        XCTAssertEqual(misplaced, [], "a `// graph:` marker sits outside a test function that calls explore(")
    }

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
        XCTAssertEqual(Set(Self.machines(in: [("Made.swift", text)]).keys), ["Outer.Inner", "Pure", "Wrapped", "Module.Handed"])
    }

    func testTheSearchFindsMachinesInEveryForm() {
        let text = """
        struct Order: Codable, Lifecycle {
        }
        enum Labelled {
            static func transition(_ state: Int, _ event: Int) -> Transition<Int, Int> { .stay }
        }
        enum A {
            enum State: Lifecycle {}
        }
        enum B {
            enum State: Hashable, Lifecycle {}
        }
        final class Host {
            let generic = StateMachine(Generic<Int>.self, initial: 0)
            let typed = StateMachine<Int, Int>(Typed.self, initial: 0)
            let named = StateMachine(initial: 0, label: "named", transition: Session.transition)
            let called = StateMachine<Int, Int>(initial: 0, label: "called") { state, event in
                Walker.transition(state, event)
            }
            typealias Span = StateMachine<Int, Int>
        }
        """
        XCTAssertEqual(Set(Self.machines(in: [("Made.swift", text)]).keys),
                       ["Order", "Labelled", "A.State", "B.State", "Generic", "Typed", "Session", "Walker"])
        XCTAssertEqual(Self.unnamed(in: [("Made.swift", text)]), [])
    }

    func testAMachineBuiltFromAnUnnamedClosureIsReported() {
        let text = """
        final class Host {
            typealias Run = StateMachine<Int, Int>
            let bare = StateMachine<Int, Int>(initial: 0, label: "bare") { state, event in
                .to(state + event)
            }
            let passed = StateMachine(initial: 0, label: "passed", transition: step)
            let aliased = Run(initial: 0, label: "aliased") { _, _ in .stay }
        }
        """
        XCTAssertEqual(Self.unnamed(in: [("Made.swift", text)]), ["Made.swift:3", "Made.swift:6", "Made.swift:7"])
        XCTAssertEqual(Self.machines(in: [("Made.swift", text)]), [:])
    }

    func testAMarkerNamesAMachineInEitherFormUnlessItIsShared() {
        let machines = ["Outer.Inner", "A.State", "B.State", "Pure"]
        XCTAssertEqual(Self.vouchedFor("Inner", among: machines), ["Outer.Inner"])
        XCTAssertEqual(Self.vouchedFor("Outer.Inner", among: machines), ["Outer.Inner"])
        XCTAssertEqual(Self.vouchedFor("A.State", among: machines), ["A.State"])
        XCTAssertEqual(Self.vouchedFor("State", among: machines), ["A.State", "B.State"], "ambiguous: the rule fails it")
        XCTAssertEqual(Self.vouchedFor("Nested.Pure", among: machines), [])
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
