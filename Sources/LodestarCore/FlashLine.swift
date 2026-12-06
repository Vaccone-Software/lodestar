import Foundation

public enum FlashLine {
    public enum Part: Equatable {
        case words(String)
        case keys([String])
    }

    public static func split(_ text: String) -> (fact: String, way: String?) {
        guard let newline = text.firstIndex(of: "\n") else { return (text, nil) }
        let way = text[text.index(after: newline)...].trimmingCharacters(in: .whitespaces)
        return (String(text[..<newline]), way.isEmpty ? nil : way)
    }

    public static func parts(_ line: String) -> [Part] {
        var parts: [Part] = []
        var words = ""
        var run: [String] = []
        func flushWords() {
            let trimmed = words.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                parts.append(.words(trimmed))
            }
            words = ""
        }
        func flushRun() {
            if !run.isEmpty {
                parts.append(.keys(run))
            }
            run = []
        }
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character == "[", let close = closing(in: line, after: index) {
                let key = String(line[line.index(after: index) ..< close])
                if !words.trimmingCharacters(in: .whitespaces).isEmpty {
                    flushRun()
                    flushWords()
                }
                words = ""
                run.append(key)
                index = line.index(after: close)
                continue
            }
            if !run.isEmpty, character != " " {
                flushRun()
            }
            words.append(character)
            index = line.index(after: index)
        }
        flushRun()
        flushWords()
        return parts
    }

    public static func plain(_ line: String) -> String {
        parts(line).map { part in
            switch part {
            case let .words(text): text
            case let .keys(keys): keys.joined(separator: " ")
            }
        }.joined(separator: " ")
    }

    private static func closing(in line: String, after open: String.Index) -> String.Index? {
        let first = line.index(after: open)
        guard first < line.endIndex else { return nil }
        let search = line.index(after: first)
        guard search <= line.endIndex else { return nil }
        return line[search...].firstIndex(of: "]")
    }
}
