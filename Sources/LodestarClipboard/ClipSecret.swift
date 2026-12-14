import Foundation
import LodestarCore

public enum ClipSecret {
    public static let blocks = String(repeating: "\u{2588}", count: 6)

    public enum Kind: String, Equatable {
        case privateKey, known, labelled, random
    }

    public struct Span: Equatable {
        public let range: NSRange
        public let kind: Kind
        public let head: Int
        public let tail: Int
    }

    public struct Masked: Equatable {
        public let text: String
        public let blocks: [NSRange]
    }

    public static func spans(in text: String) -> [Span] {
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        guard ns.length >= 8 else { return [] }
        var found: [Span] = []
        func take(_ span: Span) {
            guard span.range.length > 0,
                  !found.contains(where: { NSIntersectionRange($0.range, span.range).length > 0 })
            else { return }
            found.append(span)
        }

        for match in privateKey.matches(in: text, range: whole) {
            let body = match.range(at: 3)
            guard body.location != NSNotFound else { continue }
            take(Span(range: body, kind: .privateKey, head: 0, tail: 0))
        }
        for format in formats {
            for match in format.pattern.matches(in: text, range: whole) {
                let range = match.range
                let prefix = format.prefix(ns.substring(with: range))
                let rest = range.length - prefix
                guard format.accepts(ns.substring(with: NSRange(location: range.location + prefix,
                                                                length: rest))) else { continue }
                take(Span(range: range, kind: .known, head: prefix, tail: ends(rest)))
            }
        }
        for pattern in labelled {
            for match in pattern.matches(in: text, range: whole) {
                let value = match.range(at: 1)
                guard value.location != NSNotFound,
                      isValue(ns.substring(with: value)) else { continue }
                take(Span(range: value, kind: .labelled, head: ends(value.length), tail: ends(value.length)))
            }
        }
        let links = url.matches(in: text, range: whole).map(\.range)
        for match in token.matches(in: text, range: whole) {
            var range = match.range
            while range.length > 0, ns.character(at: range.location + range.length - 1) == 0x3D {
                range.length -= 1
            }
            guard !links.contains(where: { NSIntersectionRange($0, range).length > 0 }),
                  isRandom(ns.substring(with: range)) else { continue }
            take(Span(range: range, kind: .random, head: ends(range.length), tail: ends(range.length)))
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    public static func masked(_ text: String) -> Masked? {
        let spans = spans(in: text)
        guard !spans.isEmpty else { return nil }
        let ns = text as NSString
        var out = ""
        var ranges: [NSRange] = []
        var cursor = 0
        let blockLength = (blocks as NSString).length
        for span in spans {
            out += ns.substring(with: NSRange(location: cursor, length: span.range.location - cursor))
            out += ns.substring(with: NSRange(location: span.range.location, length: span.head))
            ranges.append(NSRange(location: (out as NSString).length, length: blockLength))
            out += blocks
            out += ns.substring(with: NSRange(location: NSMaxRange(span.range) - span.tail, length: span.tail))
            cursor = NSMaxRange(span.range)
        }
        out += ns.substring(from: cursor)
        return Masked(text: out, blocks: ranges)
    }

    static func ends(_ length: Int) -> Int {
        min(4, length / 5)
    }

    private static let privateKey = regex(
        #"(-----BEGIN ([A-Z0-9 ]*)PRIVATE KEY-----)\s*([\s\S]*?)(?=\s*-----END [A-Z0-9 ]*PRIVATE KEY-----|\s*\z)"#,
    )

    struct Format: Sendable {
        let pattern: NSRegularExpression
        let prefix: @Sendable (String) -> Int
        let accepts: @Sendable (String) -> Bool
    }

    private static let formats: [Format] = {
        func format(_ prefixes: [String], body: String, accepts: @escaping @Sendable (String) -> Bool = { _ in true }) -> Format {
            let alternation = prefixes.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
            let pattern = NSRegularExpression.constant(#"(?<![A-Za-z0-9_\-])(?:"# + alternation + ")" + body)
            return Format(pattern: pattern, prefix: { match in
                prefixes.first(where: { match.hasPrefix($0) }).map { ($0 as NSString).length } ?? 0
            }, accepts: accepts)
        }
        return [
            format(["sk-ant-api03-", "sk-ant-admin01-", "sk-ant-", "sk-proj-", "sk-svcacct-", "sk-admin-", "sk-"],
                   body: #"[A-Za-z0-9_\-]{20,}"#, accepts: hasDigit),
            format(["sk_live_", "sk_test_", "rk_live_", "rk_test_", "whsec_"], body: #"[A-Za-z0-9]{16,}"#),
            format(["github_pat_", "ghp_", "gho_", "ghu_", "ghs_", "ghr_"], body: #"[A-Za-z0-9_]{30,}"#),
            format(["glpat-"], body: #"[A-Za-z0-9_\-]{20,}"#),
            format(["lin_api_"], body: #"[A-Za-z0-9]{30,}"#),
            format(["xoxb-", "xoxp-", "xoxa-", "xoxr-", "xoxe-", "xapp-"], body: #"[A-Za-z0-9\-]{10,}"#),
            format(["AKIA", "ASIA"], body: #"[A-Z0-9]{16}(?![A-Za-z0-9])"#),
            format(["AIza"], body: #"[A-Za-z0-9_\-]{35}(?![A-Za-z0-9_\-])"#),
            format(["hf_"], body: #"[A-Za-z]{30,}(?![A-Za-z0-9])"#),
            format(["npm_"], body: #"[A-Za-z0-9]{36}(?![A-Za-z0-9])"#),
            format(["pypi-"], body: #"[A-Za-z0-9_\-]{50,}"#),
            format(["dop_v1_", "shpat_", "shpss_", "shpca_"], body: #"[a-f0-9]{32,}"#),
            format(["SG."], body: #"[A-Za-z0-9_\-]{16,}\.[A-Za-z0-9_\-]{16,}"#),
            format(["re_"], body: #"[A-Za-z0-9_]{20,}"#, accepts: { isRandom($0) }),
            format(["eyJ"], body: #"[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}"#),
        ]
    }()

    private static let secretWord =
        #"(?:password|passwd|passphrase|passcode|pwd|secret|token|api[_\-]?key|access[_\-]?key|private[_\-]?key|credentials?)"#

    private static let labelled: [NSRegularExpression] = [
        regex(#"(?i)(?<![A-Za-z0-9])[A-Za-z0-9_\-]*"# + secretWord
            + #"(?![A-Za-z])["']?[ \t]*[:=][ \t]*["']?([^\s"'`&,;<>)\]}]{4,})"#),
        regex(#"(?i)\b(?:password|passcode|passphrase)\s+is\s+["']?([^\s"'`,;<>]{4,})"#),
        regex(#"(?i)\b(?:bearer|basic)\s+([A-Za-z0-9._~+/\-]{12,}=*)"#),
        regex(#"://[^/\s:@]+:([^/\s@]{3,})@"#),
    ]

    static func isValue(_ value: String) -> Bool {
        guard let first = value.first else { return false }
        if "$<{%*•".contains(first) {
            return false
        }
        if value.hasPrefix("process.env") || value.hasPrefix("os.environ") || value.hasPrefix("ENV[") {
            return false
        }
        if Set(value).count == 1 {
            return false
        }
        let lowered = value.lowercased()
        return !["true", "false", "null", "none", "nil", "required", "optional", "undefined"].contains(lowered)
    }

    private static let url = regex(#"(?i)\b(?:https?|ftp|wss?)://[^\s<>"']+"#)
    private static let token = regex(#"(?<![A-Za-z0-9_\-+/=.])[A-Za-z0-9_\-+/=]{16,}(?![A-Za-z0-9_\-+/=])"#)

    public static func isRandom(_ run: String) -> Bool {
        let characters = Array(run.trimmingCharacters(in: ["="]))
        guard characters.count >= 16 else { return false }
        let letters = characters.filter { $0.isASCII && $0.isLetter }.count
        let digits = characters.filter { $0.isASCII && $0.isNumber }.count
        guard letters > 0, digits > 0 else { return false }
        if characters.allSatisfy({ $0.isHexDigit || $0 == "-" }) {
            return false
        }
        if characters.filter({ $0 == "-" || $0 == "_" }).count >= 3 {
            return false
        }
        if let underscore = characters.firstIndex(of: "_"), (2 ... 10).contains(underscore),
           characters[..<underscore].allSatisfy({ $0.isASCII && $0.isLowercase })
        {
            return false
        }
        let upper = characters.contains { $0.isASCII && $0.isUppercase }
        let lower = characters.contains { $0.isASCII && $0.isLowercase }
        if !(upper && lower), characters.count < 20 {
            return false
        }
        if Double(Set(characters).count) < Double(characters.count) * 0.45 {
            return false
        }
        let pieces = pieces(of: characters)
        let wordy = pieces.filter(isWord).reduce(0) { $0 + $1.count }
        return Double(wordy) <= Double(letters + digits) * 0.35
    }

    static func pieces(of characters: [Character]) -> [[Character]] {
        var pieces: [[Character]] = []
        var current: [Character] = []
        for c in characters {
            guard c.isASCII, c.isLetter || c.isNumber else {
                if !current.isEmpty {
                    pieces.append(current)
                }
                current = []
                continue
            }
            if let last = current.last {
                let breaks = last.isNumber != c.isNumber || (last.isLowercase && c.isUppercase)
                if breaks {
                    pieces.append(current); current = []
                }
            }
            current.append(c)
        }
        if !current.isEmpty {
            pieces.append(current)
        }
        return pieces
    }

    static func isWord(_ piece: [Character]) -> Bool {
        guard piece.count >= 4, piece.allSatisfy(\.isLetter) else { return false }
        let tail = piece.dropFirst()
        return tail.allSatisfy(\.isLowercase) || piece.allSatisfy(\.isUppercase)
    }

    private static func hasDigit(_ s: String) -> Bool {
        s.contains(where: \.isNumber)
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        NSRegularExpression.constant(pattern)
    }
}

public extension Clipboard.Clip {
    var masked: ClipSecret.Masked? {
        kind == .text ? ClipSecret.masked(preview) : nil
    }
}
