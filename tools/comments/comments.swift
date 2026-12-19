import Foundation

struct Comment {
    let line: Int
    let text: String
}

enum Language {
    case swift, shell, python, list, xml, yaml

    init?(path: String) {
        switch (path as NSString).pathExtension {
        case "swift": self = .swift
        case "sh": self = .shell
        case "py": self = .python
        case "txt": self = .list
        case "plist", "entitlements": self = .xml
        case "yml", "yaml": self = .yaml
        default: return nil
        }
    }

    init?(heredoc delimiter: String) {
        switch delimiter {
        case "PY": self = .python
        case "SH": self = .shell
        case "SWIFT": self = .swift
        default: return nil
        }
    }
}

enum Byte {
    static let tab = UInt8(ascii: "\t"), newline = UInt8(ascii: "\n"), space = UInt8(ascii: " ")
    static let quote = UInt8(ascii: "\""), apostrophe = UInt8(ascii: "'"), backtick = UInt8(ascii: "`")
    static let hash = UInt8(ascii: "#"), dollar = UInt8(ascii: "$"), backslash = UInt8(ascii: "\\")
    static let slash = UInt8(ascii: "/"), less = UInt8(ascii: "<"), hyphen = UInt8(ascii: "-")
    static let open = UInt8(ascii: "("), close = UInt8(ascii: ")")
    static let openBrace = UInt8(ascii: "{"), closeBrace = UInt8(ascii: "}")
    static let openBracket = UInt8(ascii: "["), closeBracket = UInt8(ascii: "]")
    static let semicolon = UInt8(ascii: ";"), colon = UInt8(ascii: ":"), comma = UInt8(ascii: ",")
    static let bar = UInt8(ascii: "|"), greater = UInt8(ascii: ">")

    static func isBlank(_ byte: UInt8) -> Bool {
        byte == space || byte == tab
    }

    static func isWord(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "A") ... UInt8(ascii: "Z"),
             UInt8(ascii: "0") ... UInt8(ascii: "9"), UInt8(ascii: "_"), 128...: true
        default: false
        }
    }
}

enum Failure: Error, CustomStringConvertible {
    case unterminated(Int)

    var description: String {
        switch self {
        case let .unterminated(line): "something opened on line \(line) never closes"
        }
    }
}

struct Lexer {
    let bytes: [UInt8]
    let firstLine: Int
    var index = 0
    var comments: [Comment] = []

    init(_ bytes: [UInt8], firstLine: Int = 1) {
        self.bytes = bytes
        self.firstLine = firstLine
    }

    var atEnd: Bool {
        index >= bytes.count
    }

    var previous: UInt8? {
        index > 0 ? bytes[index - 1] : nil
    }

    func at(_ offset: Int) -> UInt8? {
        index + offset < bytes.count ? bytes[index + offset] : nil
    }

    func starts(_ literal: String) -> Bool {
        bytes[index...].starts(with: literal.utf8)
    }

    func line(of position: Int) -> Int {
        bytes[..<position].reduce(firstLine) { $1 == Byte.newline ? $0 + 1 : $0 }
    }

    func text(from start: Int, to end: Int) -> String {
        String(decoding: bytes[start ..< end], as: UTF8.self)
    }

    mutating func note(from start: Int) {
        comments.append(Comment(line: line(of: start), text: text(from: start, to: index)))
    }

    mutating func skipLine() {
        while let byte = at(0), byte != Byte.newline {
            index += 1
        }
    }

    mutating func lineComment() {
        let start = index
        skipLine()
        if start == 0, bytes.starts(with: "#!".utf8) { return }
        note(from: start)
    }

    mutating func read(_ language: Language) throws {
        switch language {
        case .swift: try swift(nested: false)
        case .shell: try shell(until: nil)
        case .python: try python()
        case .list: list()
        case .xml: try xml()
        case .yaml: try yaml()
        }
    }
}

extension Lexer {
    mutating func blockComment() {
        let start = index
        var depth = 0
        repeat {
            if starts("/*") {
                depth += 1; index += 2
            } else if starts("*/") {
                depth -= 1; index += 2
            } else {
                index += 1
            }
        } while depth > 0 && !atEnd
        note(from: start)
    }

    mutating func swift(nested: Bool) throws {
        let start = index
        var depth = 0
        while let byte = at(0) {
            if starts("//") { lineComment(); continue }
            if starts("/*") { blockComment(); continue }
            var hashes = 0
            while at(hashes) == Byte.hash {
                hashes += 1
            }
            let followsWord = previous.map(Byte.isWord) ?? false
            if hashes > 0, !followsWord, at(hashes) == Byte.slash {
                try swiftRegex(hashes: hashes)
                continue
            }
            if at(hashes) == Byte.quote, hashes == 0 || !followsWord {
                try swiftString(hashes: hashes)
                continue
            }
            if byte == Byte.open { depth += 1 }
            if byte == Byte.close {
                if depth == 0, nested { index += 1; return }
                depth -= 1
            }
            index += 1
        }
        if nested { throw Failure.unterminated(line(of: start)) }
    }

    mutating func swiftRegex(hashes: Int) throws {
        let start = index
        let close = "/" + String(repeating: "#", count: hashes)
        index += hashes + 1
        while !atEnd {
            if starts(close) { index += close.utf8.count; return }
            index += 1
        }
        throw Failure.unterminated(line(of: start))
    }

    mutating func swiftString(hashes: Int) throws {
        let start = index
        index += hashes
        let pounds = String(repeating: "#", count: hashes)
        let delimiter = starts("\"\"\"") ? "\"\"\"" : "\""
        index += delimiter.utf8.count
        while let byte = at(0) {
            if starts("\\" + pounds) {
                index += 1 + hashes
                let interpolates = at(0) == Byte.open
                index += 1
                if interpolates { try swift(nested: true) }
                continue
            }
            if starts(delimiter + pounds) {
                if delimiter.utf8.count == 3 { try embeddedScript(from: start + hashes + 3) }
                index += delimiter.utf8.count + hashes
                return
            }
            if delimiter == "\"", byte == Byte.newline { break }
            index += 1
        }
        throw Failure.unterminated(line(of: start))
    }
}

extension Lexer {
    mutating func embeddedScript(from start: Int) throws {
        let lines = bytes[start ..< index].split(separator: Byte.newline, omittingEmptySubsequences: false).dropFirst()
        guard let first = lines.first else { return }
        let margin = first.prefix(while: Byte.isBlank).count
        guard first.dropFirst(margin).starts(with: "#!/".utf8) else { return }
        let script = lines.map { $0.dropFirst(margin) }.joined(separator: [Byte.newline])
        var inner = Lexer(Array(script), firstLine: line(of: start) + 1)
        try inner.read(.shell)
        comments += inner.comments
    }
}

extension Lexer {
    struct Heredoc {
        let delimiter: String
        let indented: Bool
    }

    var startsShellWord: Bool {
        guard let previous else { return true }
        return Byte.isBlank(previous) || previous == Byte.newline || ";&|()`".utf8.contains(previous)
    }

    mutating func shell(until close: UInt8?) throws {
        let start = index
        var depth = 0
        var cases = 0
        var heredocs: [Heredoc] = []
        while let byte = at(0) {
            switch byte {
            case Byte.hash where startsShellWord:
                lineComment()
            case Byte.backslash:
                index += 2
            case Byte.apostrophe:
                try singleQuoted(escapes: previous == Byte.dollar)
            case Byte.quote:
                try doubleQuoted()
            case Byte.backtick where close == Byte.backtick:
                index += 1
                return
            case Byte.backtick:
                index += 1
                try shell(until: Byte.backtick)
            case Byte.dollar:
                try expansion()
            case Byte.newline:
                index += 1
                for heredoc in heredocs {
                    try body(of: heredoc)
                }
                heredocs = []
            case Byte.less where starts("<<<"):
                index += 3
            case Byte.less where starts("<<"):
                heredocs.append(heredocDelimiter())
            case Byte.open:
                depth += 1
                index += 1
            case Byte.close where depth == 0 && cases == 0 && close == Byte.close:
                index += 1
                return
            case Byte.close:
                depth = max(0, depth - 1)
                index += 1
            case _ where Byte.isWord(byte) && startsShellWord:
                let word = shellWord()
                if word == "case" { cases += 1 }
                if word == "esac" { cases = max(0, cases - 1) }
            default:
                index += 1
            }
        }
        if close != nil { throw Failure.unterminated(line(of: start)) }
    }

    mutating func shellWord() -> String {
        let start = index
        while let byte = at(0), Byte.isWord(byte) {
            index += 1
        }
        return text(from: start, to: index)
    }

    mutating func singleQuoted(escapes: Bool) throws {
        let start = index
        index += 1
        while let byte = at(0) {
            if byte == Byte.apostrophe { index += 1; return }
            index += escapes && byte == Byte.backslash ? 2 : 1
        }
        throw Failure.unterminated(line(of: start))
    }

    mutating func doubleQuoted() throws {
        let start = index
        index += 1
        while let byte = at(0) {
            switch byte {
            case Byte.quote:
                index += 1
                return
            case Byte.backslash:
                index += 2
            case Byte.dollar:
                try expansion()
            case Byte.backtick:
                index += 1
                try shell(until: Byte.backtick)
            default:
                index += 1
            }
        }
        throw Failure.unterminated(line(of: start))
    }

    mutating func expansion() throws {
        let start = index
        index += 1
        if starts("((") {
            var depth = 0
            while let byte = at(0) {
                index += 1
                if byte == Byte.open { depth += 1 }
                if byte == Byte.close { depth -= 1 }
                if depth == 0 { return }
            }
            throw Failure.unterminated(line(of: start))
        }
        if at(0) == Byte.open {
            index += 1
            try shell(until: Byte.close)
            return
        }
        guard at(0) == Byte.openBrace else { return }
        index += 1
        while let byte = at(0) {
            switch byte {
            case Byte.closeBrace:
                index += 1
                return
            case Byte.backslash: index += 2
            case Byte.quote: try doubleQuoted()
            case Byte.dollar: try expansion()
            default: index += 1
            }
        }
        throw Failure.unterminated(line(of: start))
    }

    mutating func heredocDelimiter() -> Heredoc {
        index += 2
        let indented = at(0) == Byte.hyphen
        if indented { index += 1 }
        while let byte = at(0), Byte.isBlank(byte) {
            index += 1
        }
        let start = index
        while let byte = at(0), Byte.isWord(byte) || [Byte.quote, Byte.apostrophe, Byte.backslash].contains(byte) {
            index += 1
        }
        let word = text(from: start, to: index).filter { !"\"'\\".contains($0) }
        return Heredoc(delimiter: word, indented: indented)
    }

    mutating func body(of heredoc: Heredoc) throws {
        let start = index
        while !atEnd {
            let lineStart = index
            skipLine()
            var found = text(from: lineStart, to: index)
            if heredoc.indented { found = String(found.drop { $0 == "\t" }) }
            index += 1
            guard found == heredoc.delimiter else { continue }
            if let language = Language(heredoc: heredoc.delimiter) {
                var inner = Lexer(Array(bytes[start ..< lineStart]), firstLine: line(of: start))
                try inner.read(language)
                comments += inner.comments
            }
            return
        }
        throw Failure.unterminated(line(of: start))
    }
}

extension Lexer {
    mutating func python() throws {
        var depth = 0
        var startsStatement = true
        var beforeAnyStatement = true
        var bareStrings: [(comment: Comment, opensFile: Bool)] = []
        var printsItself = false
        while let byte = at(0) {
            switch byte {
            case Byte.hash:
                lineComment()
            case Byte.newline:
                index += 1
                if depth == 0 { startsStatement = true }
            case Byte.backslash:
                index += 2
            case _ where Byte.isBlank(byte):
                index += 1
            case Byte.quote, Byte.apostrophe:
                let start = index
                try pythonString()
                if startsStatement, endsStatement {
                    bareStrings.append((Comment(line: line(of: start), text: text(from: start, to: index)),
                                        beforeAnyStatement))
                }
                startsStatement = false
                beforeAnyStatement = false
            case _ where Byte.isWord(byte):
                let word = shellWord()
                if word == "__doc__" { printsItself = true }
                let isPrefix = word.count <= 2 && word.allSatisfy { "rRbBuUfF".contains($0) }
                if isPrefix, at(0) == Byte.quote || at(0) == Byte.apostrophe { continue }
                startsStatement = false
                beforeAnyStatement = false
            default:
                if "([{".utf8.contains(byte) { depth += 1 }
                if ")]}".utf8.contains(byte) { depth -= 1 }
                index += 1
                startsStatement = byte == Byte.semicolon && depth == 0
                beforeAnyStatement = false
            }
        }
        comments += bareStrings.filter { !($0.opensFile && printsItself) }.map(\.comment)
    }

    var endsStatement: Bool {
        let rest = bytes[index...].drop(while: Byte.isBlank).first
        return rest == nil || [Byte.newline, Byte.hash, Byte.semicolon].contains(rest)
    }

    mutating func pythonString() throws {
        let start = index
        let quote = text(from: index, to: index + 1)
        let triple = String(repeating: quote, count: 3)
        let delimiter = starts(triple) ? triple : quote
        index += delimiter.utf8.count
        while let byte = at(0) {
            if byte == Byte.backslash { index += 2; continue }
            if starts(delimiter) { index += delimiter.utf8.count; return }
            if delimiter == quote, byte == Byte.newline { break }
            index += 1
        }
        throw Failure.unterminated(line(of: start))
    }
}

extension Lexer {
    mutating func list() {
        while let byte = at(0) {
            if byte == Byte.hash, previous.map({ Byte.isBlank($0) || $0 == Byte.newline }) ?? true {
                lineComment()
            } else {
                index += 1
            }
        }
    }

    mutating func xml() throws {
        while !atEnd {
            guard starts("<!--") else { index += 1; continue }
            let start = index
            while !starts("-->") {
                index += 1
                if atEnd { throw Failure.unterminated(line(of: start)) }
            }
            index += 3
            note(from: start)
        }
    }
}

extension Lexer {
    mutating func yaml() throws {
        var lineStart = 0
        var tokenStart = 0
        var key = ""
        var keyColumn = 0
        var startsToken = true
        var flow = 0
        while let byte = at(0) {
            let endsHere = at(1).map { Byte.isBlank($0) || $0 == Byte.newline } ?? true
            switch byte {
            case Byte.newline:
                index += 1
                lineStart = index
                startsToken = true
            case _ where Byte.isBlank(byte):
                index += 1
            case Byte.hash where index == lineStart || previous.map(Byte.isBlank) == true:
                lineComment()
            case Byte.quote where startsToken, Byte.apostrophe where startsToken:
                tokenStart = index
                startsToken = false
                try yamlQuoted(byte)
            case Byte.bar where startsToken && flow == 0, Byte.greater where startsToken && flow == 0:
                try yamlBlock(isScript: key == "run", deeperThan: keyColumn)
                lineStart = index
            case Byte.hyphen where startsToken && endsHere:
                key = ""
                keyColumn = index - lineStart
                index += 1
            case Byte.openBracket where startsToken, Byte.openBrace where startsToken:
                flow += 1
                index += 1
            case Byte.closeBracket where flow > 0, Byte.closeBrace where flow > 0:
                flow -= 1
                index += 1
                startsToken = false
            case Byte.comma where flow > 0:
                index += 1
                startsToken = true
            case Byte.colon where endsHere:
                key = text(from: tokenStart, to: index)
                keyColumn = max(0, tokenStart - lineStart)
                index += 1
                startsToken = true
            default:
                if startsToken { tokenStart = index }
                startsToken = false
                index += 1
            }
        }
    }

    mutating func yamlQuoted(_ quote: UInt8) throws {
        let start = index
        index += 1
        while let byte = at(0) {
            if quote == Byte.quote, byte == Byte.backslash { index += 2; continue }
            index += 1
            if byte == quote { return }
        }
        throw Failure.unterminated(line(of: start))
    }

    mutating func yamlBlock(isScript: Bool, deeperThan column: Int) throws {
        while let byte = at(0), byte != Byte.newline {
            if byte == Byte.hash, previous.map(Byte.isBlank) == true { lineComment() } else { index += 1 }
        }
        index += 1
        let start = index
        var margin: Int?
        var script: [[UInt8]] = []
        while !atEnd {
            let lineStart = index
            let indent = bytes[index...].prefix { $0 == Byte.space }.count
            let isEmpty = at(indent).map { $0 == Byte.newline } ?? true
            guard isEmpty || indent > column else { break }
            skipLine()
            if !isEmpty, margin == nil { margin = indent }
            script.append(Array(bytes[lineStart ..< index].dropFirst(margin ?? indent)))
            index += 1
        }
        index = min(index, bytes.count)
        guard isScript else { return }
        var inner = Lexer(Array(script.joined(separator: [Byte.newline])), firstLine: line(of: min(start, bytes.count)))
        try inner.read(.shell)
        comments += inner.comments
    }
}

var allowedPrefixes: [String] = []
var allowedSourceLines: [Regex<AnyRegexOutput>] = []
var allowedLines: Set<String> = []
var paths: [String] = []
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    switch argument {
    case "--allow": allowedPrefixes += arguments.popFirst().map { [$0] } ?? []
    case "--allow-line": allowedLines.formUnion(arguments.popFirst().map { [$0] } ?? [])
    case "--allow-source-line":
        guard let pattern = arguments.popFirst().flatMap({ try? Regex($0) }) else { fail("--allow-source-line needs a pattern") }
        allowedSourceLines.append(pattern)
    default: paths.append(argument)
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("✕ comments: \(message)\n".utf8))
    exit(2)
}

var found = 0
for path in paths {
    guard let language = Language(path: path) else { fail("no lexer for \(path)") }
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("couldn't read \(path)") }
    var lexer = Lexer(Array(text.utf8))
    do {
        try lexer.read(language)
    } catch {
        fail("couldn't read \(path): \(error)")
    }
    let sourceLines = text.split(separator: "\n", omittingEmptySubsequences: false)
    for comment in lexer.comments.sorted(by: { $0.line < $1.line }) {
        if allowedLines.contains(comment.text) || allowedPrefixes.contains(where: comment.text.hasPrefix) { continue }
        if allowedSourceLines.contains(where: { sourceLines[comment.line - 1].wholeMatch(of: $0) != nil }) { continue }
        print("\(path):\(comment.line): \(comment.text.split(separator: "\n").first?.prefix(100) ?? "")")
        found += 1
    }
}

if found > 0 {
    print("✕ \(found) comment\(found == 1 ? "" : "s"): Lodestar keeps none. Say it in a name, a type or a test, or leave it out.")
    exit(1)
}
