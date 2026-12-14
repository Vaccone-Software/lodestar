import Foundation

public enum EditorConfidence {
    public static let standard = 4.0
    public static let full = 0.0

    public static func weighable(sentence: String, corrected: String, language: String)
        -> (issues: [EditorIssue], grammar: [Int])?
    {
        let text = sentence as NSString
        let whole = NSRange(location: 0, length: text.length)
        guard EditorDiff.isReading(text: text, sentence: whole, corrected: corrected) else { return nil }
        let issues = EditorDiff.issues(text: text, sentence: whole, corrected: corrected,
                                       guards: EditorGuards(), protected: [])
        let grammar = issues.indices.filter { !isSpelling(issues[$0], language: language) }
        guard !grammar.isEmpty else { return nil }
        let ordered = issues.sorted { $0.range.location < $1.range.location }
        for (a, b) in zip(ordered, ordered.dropFirst())
            where NSMaxRange(a.range) > b.range.location
        {
            return nil
        }
        return (issues, grammar)
    }

    public static func fixed(_ sentence: String, by issue: EditorIssue) -> String {
        (sentence as NSString).replacingCharacters(in: issue.range, with: issue.replacement)
    }

    public static func gated(sentence: String, corrected: String, issues: [EditorIssue], grammar: [Int],
                             margins: [Double], threshold: Double) -> (answer: String, dropped: Int)
    {
        guard margins.count == grammar.count else { return (corrected, 0) }
        let dropped = Set(zip(grammar, margins).filter { $0.1 < threshold }.map(\.0))
        guard !dropped.isEmpty else { return (corrected, 0) }
        var text = sentence as NSString
        for index in issues.indices.sorted(by: { issues[$0].range.location > issues[$1].range.location })
            where !dropped.contains(index)
        {
            text = text.replacingCharacters(in: issues[index].range, with: issues[index].replacement) as NSString
        }
        return (text as String, dropped.count)
    }

    static func isSpelling(_ issue: EditorIssue, language: String) -> Bool {
        issue.original.split(whereSeparator: \.isWhitespace).count == 1
            && issue.replacement.split(whereSeparator: \.isWhitespace).count == 1
            && EditorSpelling.isMisspelled(issue.original, language: language)
    }
}
