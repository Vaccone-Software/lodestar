import Foundation

public struct Vim {
    public enum Mode: Equatable, Sendable {
        case normal
        case insert
        case visual(line: Bool)
    }

    public enum Key: Equatable, Sendable {
        case char(Character)
        case escape, delete, left, right, up, down
        case control(Character)
    }

    public enum Effect: Equatable, Sendable {
        case enterInsert
        case yank(String)
        case flash(String)
        case spellFix(Int)
        case spellKeep(Int)
        case view(whole: Bool)
        case unhandled
    }

    public private(set) var mode: Mode = .normal

    private var count: Int?
    private var op: Character?
    private var opCount: Int?
    private var awaiting: Character?
    private var pendingG = false
    private var pendingCoerce: Int?
    private var pendingSpell: Character?
    public var spellMarks: [Range<Int>] = []
    private var pendingObject: Character?
    private var surround: Character?
    private var surroundFrom: Character?
    private var wrapRange: Range<Int>?
    private var lastFind: (key: Character, target: Character)?
    public var visualLine: ((Draft.Buffer, Int, Bool) -> Int?)?
    public var isWord: (String) -> Bool = { CommonWords.isCommon($0) }

    public var pendingFind: Character? {
        guard let awaiting, "ftFT".contains(awaiting) else { return nil }
        return awaiting
    }

    public static func findTargets(kind: Character, in buffer: Draft.Buffer) -> [Int] {
        let chars = buffer.characters
        var seen = Set<Character>()
        var positions: [Int] = []
        if kind == "f" || kind == "t" {
            var i = buffer.cursor + (kind == "t" ? 2 : 1)
            while i < chars.count {
                let c = chars[i]
                if !c.isWhitespace, seen.insert(c).inserted {
                    positions.append(i)
                }
                i += 1
            }
        } else {
            var i = buffer.cursor - (kind == "T" ? 2 : 1)
            while i >= 0 {
                let c = chars[i]
                if !c.isWhitespace, seen.insert(c).inserted {
                    positions.append(i)
                }
                i -= 1
            }
        }
        return positions
    }

    public private(set) var visualAnchor = 0

    private struct Snapshot: Equatable { let characters: [Character]; let cursor: Int }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private static let historyCap = 200

    private var recording: [Key] = []
    private var lastChange: [Key] = []
    private var lastVisual: (op: Character, length: Int, line: Bool)?
    private var lastVisualInsert: [Key] = []
    private var inVisualChange = false
    private var inserted: [Key] = []
    private var insertOpen = false
    private var replaying = false

    public init() {}

    static let countCap = 9999
    public static let sizeCap = 20000

    public var isPending: Bool {
        count != nil || op != nil || awaiting != nil || pendingG || pendingObject != nil || pendingSpell != nil
            || pendingCoerce != nil
            || surround != nil || wrapRange != nil
    }

    public func selection(in buffer: Draft.Buffer) -> Range<Int>? {
        guard case let .visual(line) = mode else { return buffer.selection }
        let a = min(visualAnchor, buffer.cursor), b = max(visualAnchor, buffer.cursor)
        if line {
            return buffer.lineStart(from: a) ..< min(buffer.count, buffer.lineEnd(from: b) + 1)
        }
        return a ..< min(buffer.count, b + 1)
    }

    public mutating func enterNormal(_ buffer: inout Draft.Buffer) {
        mode = .normal
        insertOpen = false
        inserted = []
        recording = []
        clampNormal(&buffer)
    }

    public mutating func point(at index: Int, buffer: inout Draft.Buffer) {
        if mode != .insert {
            clearPending()
            mode = .normal
        }
        buffer.setCursor(index)
        clampNormal(&buffer)
    }

    public mutating func visual(anchor: Int, cursor: Int, line: Bool, buffer: inout Draft.Buffer) {
        if mode == .insert {
            leaveInsert(&buffer)
        }
        clearPending()
        mode = .visual(line: line)
        let last = max(0, buffer.count - 1)
        visualAnchor = min(max(anchor, 0), last)
        buffer.setCursor(min(max(cursor, 0), buffer.count))
        clampNormal(&buffer)
    }

    public mutating func startInsert() {
        guard mode != .insert else { return }
        clearPending()
        mode = .insert
        insertOpen = false
        inserted = []
    }

    public mutating func startInsert(_ buffer: Draft.Buffer) {
        guard mode != .insert else { return }
        snapshot(buffer)
        startInsert()
    }

    public mutating func undoInsertRun(_ buffer: inout Draft.Buffer, redo: Bool = false) -> [Effect] {
        guard mode == .insert else { return [] }
        let here = Snapshot(characters: buffer.characters, cursor: buffer.cursor)
        if redo {
            guard let next = redoStack.popLast() else { return [.flash("⌂ nothing to redo")] }
            undoStack.append(here)
            buffer.restore(characters: next.characters, cursor: next.cursor)
        } else {
            var target: Snapshot?
            while let last = undoStack.popLast() {
                if last.characters == here.characters, last.cursor == here.cursor {
                    continue
                }
                target = last
                break
            }
            guard let target else { return [.flash("⌂ nothing to undo")] }
            redoStack.append(here)
            buffer.restore(characters: target.characters, cursor: target.cursor)
        }
        undoStack.append(Snapshot(characters: buffer.characters, cursor: buffer.cursor))
        if undoStack.count > Self.historyCap {
            undoStack.removeFirst()
        }
        insertOpen = false
        inserted = []
        recording = []
        return []
    }

    public mutating func markInsertBoundary(_ buffer: Draft.Buffer) {
        guard mode == .insert, !replaying else { return }
        if let last = undoStack.last, last.characters == buffer.characters, last.cursor == buffer.cursor {
            redoStack = []
            return
        }
        snapshot(buffer)
    }

    public mutating func replaceKeepingCursor(_ range: Range<Int>, with text: String,
                                              buffer: inout Draft.Buffer)
    {
        snapshot(buffer)
        place(range, with: text, buffer: &buffer)
    }

    public mutating func replaceKeepingCursor(_ edits: [(range: Range<Int>, text: String)],
                                              buffer: inout Draft.Buffer)
    {
        guard !edits.isEmpty else { return }
        snapshot(buffer)
        for edit in edits {
            place(edit.range, with: edit.text, buffer: &buffer)
        }
    }

    private mutating func place(_ range: Range<Int>, with text: String, buffer: inout Draft.Buffer) {
        let held = buffer.cursor
        let rewrite = buffer.rewrite(range, with: text)
        guard case .visual = mode else { return }
        let first = rewrite.moved(min(visualAnchor, held))
        let last = max(first, rewrite.moved(max(visualAnchor, held) + 1) - 1)
        let anchorLeads = visualAnchor <= held
        visualAnchor = anchorLeads ? first : last
        buffer.setCursor(anchorLeads ? last : first)
    }

    @discardableResult
    public mutating func speakOver(_ range: Range<Int>, with text: String,
                                   buffer: inout Draft.Buffer) -> [Effect]
    {
        switch mode {
        case .normal:
            return []
        case .insert:
            replaceForSpeech(range, with: text, buffer: &buffer)
            return []
        case .visual:
            replaceForSpeech(range, with: text, buffer: &buffer)
            lastVisual = nil
            return enterInsert(&buffer, snapshotTaken: true)
        }
    }

    private mutating func replaceForSpeech(_ range: Range<Int>, with text: String, buffer: inout Draft.Buffer) {
        snapshot(buffer)
        let target = min(range.lowerBound, buffer.count) ..< min(range.upperBound, buffer.count)
        buffer.replace(target, with: text)
        buffer.setCursor(target.lowerBound + text.count)
    }

    public mutating func typed(_ text: String) {
        guard mode == .insert, !replaying else { return }
        for character in text {
            inserted.append(.char(character))
        }
    }

    public mutating func insertBackspace() {
        guard mode == .insert, !replaying else { return }
        if case .char = inserted.last {
            inserted.removeLast()
        } else {
            inserted.append(.delete)
        }
    }

    public mutating func leaveInsert(_ buffer: inout Draft.Buffer) {
        guard mode == .insert else { return }
        mode = .normal
        if buffer.cursor > buffer.lineStart(from: buffer.cursor) {
            buffer.setCursor(buffer.cursor - 1)
        }
        clampNormal(&buffer)
        if !replaying, insertOpen {
            if visualInsertOpen {
                lastVisualInsert = inserted
                lastChange = []
            } else {
                lastChange = recording + inserted + [.escape]
            }
        }
        visualInsertOpen = false
        insertOpen = false
        recording = []
        inserted = []
    }

    public mutating func key(_ key: Key, buffer: inout Draft.Buffer, pasteboard: () -> String?) -> [Effect] {
        if !replaying {
            recording.append(key)
        }
        let effects: [Effect] = switch mode {
        case .insert:
            [.unhandled]
        case .normal, .visual:
            command(key, &buffer, pasteboard: pasteboard)
        }
        if !isPending, mode != .insert, !replaying, !changed {
            recording = []
        }
        changed = false
        return effects
    }

    private var changed = false

    private mutating func command(_ key: Key, _ buffer: inout Draft.Buffer, pasteboard: () -> String?) -> [Effect] {
        if let awaiting {
            self.awaiting = nil
            guard case let .char(c) = key else { clearPending(); return [] }
            return resolveAwaited(awaiting, c, &buffer)
        }
        if surround != nil || wrapRange != nil {
            guard case let .char(c) = key else { clearPending(); return [] }
            return resolveSurround(c, &buffer)
        }
        if pendingObject != nil {
            guard case let .char(c) = key else { clearPending(); return [] }
            let kind = pendingObject!
            pendingObject = nil
            return applyTextObject(kind: kind, c, &buffer, pasteboard: pasteboard)
        }
        if let n = pendingCoerce {
            pendingCoerce = nil
            guard case let .char(c) = key, let style = Self.coerceStyles[c] else { clearPending(); return [] }
            return coerce(to: style, words: n, &buffer)
        }
        if pendingG {
            pendingG = false
            switch key {
            case .char("g"): return applyMotion(.line((count ?? 1) - 1), &buffer, pasteboard: pasteboard)
            default: clearPending(); return []
            }
        }
        if let prefix = pendingSpell {
            pendingSpell = nil
            guard case let .char(c) = key else { clearPending(); return [] }
            return spell(prefix, c, &buffer)
        }

        switch key {
        case .escape:
            if isPending {
                clearPending(); return []
            }
            if case .visual = mode {
                mode = .normal; clampNormal(&buffer); return []
            }
            return [.unhandled]
        case .left: return applyMotion(.left, &buffer, pasteboard: pasteboard)
        case .right: return applyMotion(.right, &buffer, pasteboard: pasteboard)
        case .up: return applyMotion(.lineUp, &buffer, pasteboard: pasteboard)
        case .down: return applyMotion(.lineDown, &buffer, pasteboard: pasteboard)
        case .delete: return applyMotion(.left, &buffer, pasteboard: pasteboard)
        case let .control(c):
            if c == "r" {
                return redo(&buffer)
            }
            return [.unhandled]
        case let .char(c):
            return character(c, &buffer, pasteboard: pasteboard)
        }
    }

    private mutating func character(_ c: Character, _ buffer: inout Draft.Buffer, pasteboard: () -> String?) -> [Effect] {
        if c.isNumber, let digit = c.wholeNumberValue, !(digit == 0 && count == nil) {
            count = min(Self.countCap, (count ?? 0) * 10 + digit)
            return []
        }
        let inVisual = if case .visual = mode {
            true
        } else {
            false
        }

        if op == nil, "dcy".contains(c), !inVisual {
            op = c
            opCount = count
            count = nil
            return []
        }
        if op == "c", c == "r" {
            pendingCoerce = min(Self.countCap, (opCount ?? 1) * (count ?? 1))
            op = nil; opCount = nil; count = nil
            return []
        }
        if let pending = op, pending == c {
            let n = min(Self.countCap, (opCount ?? 1) * (count ?? 1))
            op = nil; opCount = nil; count = nil
            return operate(pending, .lines(n), &buffer, pasteboard: pasteboard)
        }
        if op != nil || inVisual, c == "i" || c == "a" {
            pendingObject = c
            return []
        }

        switch c {
        case "h": return applyMotion(.left, &buffer, pasteboard: pasteboard)
        case "l", " ": return applyMotion(.right, &buffer, pasteboard: pasteboard)
        case "j": return applyMotion(.lineDown, &buffer, pasteboard: pasteboard)
        case "k": return applyMotion(.lineUp, &buffer, pasteboard: pasteboard)
        case "w": return applyMotion(.wordForward(big: false), &buffer, pasteboard: pasteboard)
        case "W": return applyMotion(.wordForward(big: true), &buffer, pasteboard: pasteboard)
        case "b": return applyMotion(.wordBack(big: false), &buffer, pasteboard: pasteboard)
        case "B": return applyMotion(.wordBack(big: true), &buffer, pasteboard: pasteboard)
        case "e": return applyMotion(.wordEnd(big: false), &buffer, pasteboard: pasteboard)
        case "E": return applyMotion(.wordEnd(big: true), &buffer, pasteboard: pasteboard)
        case "0": return applyMotion(.lineStart, &buffer, pasteboard: pasteboard)
        case "^": return applyMotion(.firstNonBlank, &buffer, pasteboard: pasteboard)
        case "$": return applyMotion(.lineEnd, &buffer, pasteboard: pasteboard)
        case "G": return applyMotion(count.map { .line($0 - 1) } ?? .lastLine, &buffer, pasteboard: pasteboard)
        case "g": pendingG = true; return []
        case "]", "[", "z": pendingSpell = c; return []
        case "f", "t", "F", "T": awaiting = c; return []
        case ";":
            guard let find = lastFind else { return [] }
            return applyMotion(.find(find.key, find.target), &buffer, pasteboard: pasteboard)
        case ",":
            guard let find = lastFind else { return [] }
            let reversed: Character = switch find.key {
            case "f": "F"
            case "F": "f"
            case "t": "T"
            default: "t"
            }
            return applyMotion(.find(reversed, find.target), &buffer, pasteboard: pasteboard)
        case "{": return applyMotion(.paragraphBack, &buffer, pasteboard: pasteboard)
        case "}": return applyMotion(.paragraphForward, &buffer, pasteboard: pasteboard)
        case "%": return applyMotion(.matchBracket, &buffer, pasteboard: pasteboard)
        default: break
        }

        if op != nil {
            clearPending(); return []
        }

        if inVisual {
            return visualCommand(c, &buffer, pasteboard: pasteboard)
        }

        let n = count ?? 1
        count = nil
        switch c {
        case "i": return enterInsert(&buffer)
        case "a":
            if buffer.cursor < buffer.lineEnd(from: buffer.cursor) {
                buffer.setCursor(buffer.cursor + 1)
            }
            return enterInsert(&buffer)
        case "I": buffer.setCursor(firstNonBlank(buffer, from: buffer.cursor)); return enterInsert(&buffer)
        case "A": buffer.setCursor(buffer.lineEnd(from: buffer.cursor)); return enterInsert(&buffer)
        case "o":
            snapshot(buffer)
            let end = buffer.lineEnd(from: buffer.cursor)
            buffer.replace(end ..< end, with: "\n")
            return enterInsert(&buffer, snapshotTaken: true)
        case "O":
            snapshot(buffer)
            let start = buffer.lineStart(from: buffer.cursor)
            buffer.replace(start ..< start, with: "\n")
            buffer.setCursor(start)
            return enterInsert(&buffer, snapshotTaken: true)
        case "x":
            return operate("d", .chars(n), &buffer, pasteboard: pasteboard)
        case "X":
            return operate("d", .charsBack(n), &buffer, pasteboard: pasteboard)
        case "s":
            surround = "s"
            return []
        case "S":
            return operate("c", .lines(n), &buffer, pasteboard: pasteboard)
        case "D":
            return operate("d", .toLineEnd, &buffer, pasteboard: pasteboard)
        case "C":
            return operate("c", .toLineEnd, &buffer, pasteboard: pasteboard)
        case "Y":
            return operate("y", .toLineEnd, &buffer, pasteboard: pasteboard)
        case "r":
            awaiting = "r"; count = n == 1 ? nil : n; return []
        case "~":
            snapshot(buffer)
            for _ in 0 ..< n where buffer.cursor < buffer.lineEnd(from: buffer.cursor) {
                let ch = buffer.characters[buffer.cursor]
                let flipped = ch.isUppercase ? ch.lowercased() : ch.uppercased()
                buffer.replace(buffer.cursor ..< buffer.cursor + 1, with: flipped)
            }
            clampNormal(&buffer)
            noteChange()
            return []
        case "J":
            snapshot(buffer)
            for _ in 0 ..< max(1, n - 1) {
                join(&buffer)
            }
            noteChange()
            return []
        case "p", "P":
            guard let text = pasteboard(), !text.isEmpty else { return [.flash("⌂ nothing to paste")] }
            snapshot(buffer)
            for _ in 0 ..< n {
                put(text, after: c == "p", &buffer)
                if buffer.count >= Self.sizeCap {
                    break
                }
            }
            noteChange()
            return []
        case "u":
            return undo(&buffer)
        case "v":
            mode = .visual(line: false); visualAnchor = buffer.cursor; return []
        case "V":
            mode = .visual(line: true); visualAnchor = buffer.cursor; return []
        case ".":
            return repeatLast(&buffer, pasteboard: pasteboard, times: n)
        default:
            return [.unhandled]
        }
    }

    private mutating func visualCommand(_ c: Character, _ buffer: inout Draft.Buffer, pasteboard: () -> String?) -> [Effect] {
        guard let range = selection(in: buffer), case let .visual(line) = mode else { return [] }
        count = nil
        guard buffer.count > 0 else {
            mode = .normal
            clampNormal(&buffer)
            return []
        }
        if c == "s" {
            surround = "s"
            return []
        }
        if "dxDXcyYpP~uUJ".contains(c), !replaying {
            let lines = buffer.lineIndex(of: max(range.lowerBound, range.upperBound - 1)) - buffer.lineIndex(of: range.lowerBound) + 1
            lastVisual = (c, line ? lines : range.count, line)
            lastVisualInsert = []
            lastChange = []
        }
        inVisualChange = true
        defer { inVisualChange = false }
        switch c {
        case "o":
            let anchor = visualAnchor
            visualAnchor = buffer.cursor
            buffer.setCursor(anchor)
            return []
        case "v": mode = .visual(line: false); return []
        case "V": mode = .visual(line: true); return []
        case "d", "x", "D", "X":
            let linewise = line || c == "D" || c == "X"
            let target = linewise ? lineRange(covering: range, buffer) : range
            snapshot(buffer)
            delete(target, linewise: linewise, &buffer)
            mode = .normal
            clampNormal(&buffer)
            noteChange()
            return []
        case "c":
            snapshot(buffer)
            let target = line ? lineRange(covering: range, buffer, keepNewline: true) : range
            buffer.replace(target, with: "")
            mode = .normal
            return enterInsert(&buffer, snapshotTaken: true)
        case "y", "Y":
            let linewise = line || c == "Y"
            let target = linewise ? lineRange(covering: range, buffer) : range
            var text = buffer.slice(target)
            if linewise, !text.hasSuffix("\n") {
                text += "\n"
            }
            mode = .normal
            buffer.setCursor(target.lowerBound)
            clampNormal(&buffer)
            return [.yank(text)]
        case "p", "P":
            guard let text = pasteboard(), !text.isEmpty else { return [.flash("⌂ nothing to paste")] }
            snapshot(buffer)
            let target = line ? lineRange(covering: range, buffer, keepNewline: true) : range
            buffer.replace(target, with: line && text.hasSuffix("\n") ? String(text.dropLast()) : text)
            buffer.setCursor(max(target.lowerBound, buffer.cursor - 1))
            mode = .normal
            clampNormal(&buffer)
            noteChange()
            return []
        case "~", "u", "U":
            snapshot(buffer)
            let text = buffer.slice(range)
            let flipped: String = switch c {
            case "u": text.lowercased()
            case "U": text.uppercased()
            default: text.map { ch in ch.isUppercase ? ch.lowercased() : ch.uppercased() }.joined()
            }
            buffer.replace(range, with: flipped)
            buffer.setCursor(range.lowerBound)
            mode = .normal
            clampNormal(&buffer)
            noteChange()
            return []
        case "J":
            snapshot(buffer)
            let lines = max(1, buffer.lineIndex(of: range.upperBound - 1) - buffer.lineIndex(of: range.lowerBound))
            buffer.setCursor(range.lowerBound)
            for _ in 0 ..< lines {
                join(&buffer)
            }
            mode = .normal
            noteChange()
            return []
        default:
            return [.unhandled]
        }
    }

    private enum Motion {
        case left, right, lineUp, lineDown
        case wordForward(big: Bool), wordBack(big: Bool), wordEnd(big: Bool)
        case lineStart, firstNonBlank, lineEnd
        case line(Int), lastLine
        case find(Character, Character, adjacent: Bool = false)
        case paragraphBack, paragraphForward
        case matchBracket
    }

    private struct Target {
        let index: Int
        var inclusive = false
        var linewise = false
    }

    private mutating func applyMotion(_ motion: Motion, _ buffer: inout Draft.Buffer, pasteboard: () -> String?) -> [Effect] {
        let n = min(Self.countCap, (count ?? 1) * (op != nil ? (opCount ?? 1) : 1))
        count = nil
        var target: Target?
        var cursor = buffer.cursor
        var lastFrom = cursor
        for turn in 0 ..< n {
            var stepping = motion
            if turn > 0, case let .find(kind, c, _) = motion {
                stepping = .find(kind, c)
            }
            guard let step = resolve(stepping, from: cursor, buffer), step.index != cursor || target == nil else {
                if case .find = motion {
                    target = nil
                }
                break
            }
            lastFrom = cursor
            cursor = step.index
            target = step
        }
        guard var landed = target else {
            if op != nil {
                clearPending()
            }
            return []
        }
        if let pending = op {
            op = nil; opCount = nil
            if pending == "c", case let .wordForward(big) = motion, buffer.cursor < buffer.count,
               !buffer.characters[buffer.cursor].isWhitespace
            {
                var end = buffer.cursor
                let kind = cls(buffer.characters[end], big: big)
                while end + 1 < buffer.count, cls(buffer.characters[end + 1], big: big) == kind,
                      buffer.characters[end + 1] != "\n"
                {
                    end += 1
                }
                var steps = n - 1
                while steps > 0 {
                    end = wordEnd(from: end, big: big, buffer)
                    steps -= 1
                }
                return operate(pending, .range(buffer.cursor ..< min(buffer.count, end + 1)), &buffer, pasteboard: pasteboard)
            }
            if case .wordForward = motion, landed.index > buffer.lineEnd(from: lastFrom) {
                let end = buffer.lineEnd(from: lastFrom)
                landed = Target(index: end == lastFrom && pending == "d" ? end + 1 : end)
            }
            let span = span(from: buffer.cursor, to: landed, buffer)
            return operate(pending, span, &buffer, pasteboard: pasteboard)
        }
        buffer.setCursor(landed.index)
        if mode == .normal {
            clampNormal(&buffer)
        }
        return []
    }

    private enum Span {
        case range(Range<Int>)
        case lines(Int)
        case chars(Int)
        case charsBack(Int)
        case toLineEnd
        case lineRange(Range<Int>)
    }

    private func span(from start: Int, to target: Target, _ buffer: Draft.Buffer) -> Span {
        if target.linewise {
            let a = min(start, target.index), b = max(start, target.index)
            return .lineRange(buffer.lineStart(from: a) ..< buffer.lineEnd(from: b))
        }
        let a = min(start, target.index), b = max(start, target.index)
        let end = target.inclusive ? min(buffer.count, b + 1) : b
        return .range(a ..< end)
    }

    private func resolve(_ motion: Motion, from cursor: Int, _ buffer: Draft.Buffer) -> Target? {
        let chars = buffer.characters
        switch motion {
        case .left:
            guard cursor > 0, chars[cursor - 1] != "\n" else { return nil }
            return Target(index: cursor - 1)
        case .right:
            let limit = mode == .insert ? chars.count : max(0, buffer.lineEnd(from: cursor) - (op == nil ? 1 : 0))
            guard cursor < limit || (op != nil && cursor < buffer.lineEnd(from: cursor)) else { return nil }
            return Target(index: min(cursor + 1, buffer.lineEnd(from: cursor)))
        case .lineUp:
            if op == nil, let landed = visualLine?(buffer, cursor, false), landed != cursor {
                return Target(index: landed, linewise: true)
            }
            var copy = buffer; copy.setCursor(cursor); copy.moveUp()
            guard buffer.lineStart(from: cursor) > 0 else { return nil }
            return Target(index: copy.cursor, linewise: true)
        case .lineDown:
            if op == nil, let landed = visualLine?(buffer, cursor, true), landed != cursor {
                return Target(index: landed, linewise: true)
            }
            guard buffer.lineEnd(from: cursor) < chars.count else { return nil }
            var copy = buffer; copy.setCursor(cursor); copy.moveDown()
            return Target(index: copy.cursor, linewise: true)
        case let .wordForward(big):
            guard cursor < chars.count else { return nil }
            return Target(index: wordForward(from: cursor, big: big, buffer))
        case let .wordBack(big):
            guard cursor > 0 else { return nil }
            return Target(index: wordBack(from: cursor, big: big, buffer))
        case let .wordEnd(big):
            guard cursor < chars.count else { return nil }
            return Target(index: wordEnd(from: cursor, big: big, buffer), inclusive: true)
        case .lineStart:
            return Target(index: buffer.lineStart(from: cursor))
        case .firstNonBlank:
            return Target(index: firstNonBlank(buffer, from: cursor))
        case .lineEnd:
            let end = buffer.lineEnd(from: cursor)
            let start = buffer.lineStart(from: cursor)
            guard end > start else { return Target(index: start, inclusive: false) }
            return Target(index: end - 1, inclusive: true)
        case let .line(number):
            let start = buffer.lineStartOfLine(number)
            return Target(index: firstNonBlank(buffer, from: start), linewise: true)
        case .lastLine:
            let start = buffer.lineStart(from: chars.count)
            return Target(index: firstNonBlank(buffer, from: start), linewise: true)
        case let .find(kind, c, adjacent):
            if adjacent {
                let beside = kind == "t" ? cursor + 1 : cursor - 1
                if chars.indices.contains(beside), chars[beside] == c {
                    return Target(index: cursor, inclusive: kind == "t")
                }
            }
            switch kind {
            case "f", "t":
                var i = cursor + 1
                if kind == "t" {
                    i += 1
                }
                while i < chars.count {
                    if chars[i] == c {
                        let destination = kind == "t" ? navigableBefore(i, after: cursor, chars) : i
                        if let destination {
                            return Target(index: destination, inclusive: true)
                        }
                    }
                    i += 1
                }
                return nil
            default:
                var i = cursor - 1
                if kind == "T" {
                    i -= 1
                }
                while i >= 0 {
                    if chars[i] == c {
                        let destination = kind == "T" ? navigableAfter(i, before: cursor, chars) : i
                        if let destination {
                            return Target(index: destination)
                        }
                    }
                    i -= 1
                }
                return nil
            }
        case .paragraphBack:
            var i = buffer.lineStart(from: cursor)
            if i > 0 {
                i -= 1
            }
            while i > 0, buffer.lineIsBlank(at: i) {
                i = buffer.lineStart(from: i) - 1
            }
            while i > 0, !buffer.lineIsBlank(at: i) {
                i = buffer.lineStart(from: i) - 1
            }
            return Target(index: max(0, i < 0 ? 0 : buffer.lineStart(from: max(0, i))))
        case .paragraphForward:
            var i = buffer.lineEnd(from: cursor)
            while i < chars.count, buffer.lineIsBlank(at: i) {
                i = buffer.lineEnd(from: i + 1)
            }
            while i < chars.count, !buffer.lineIsBlank(at: i) {
                i = buffer.lineEnd(from: i + 1)
            }
            return Target(index: min(chars.count, i))
        case .matchBracket:
            guard let match = matchingBracket(from: cursor, buffer) else { return nil }
            return Target(index: match, inclusive: true)
        }
    }

    private static let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}", "<": ">"]
    private static let closers: [Character: Character] = [")": "(", "]": "[", "}": "{", ">": "<"]

    private func matchingBracket(from cursor: Int, _ buffer: Draft.Buffer) -> Int? {
        let chars = buffer.characters
        let lineEnd = buffer.lineEnd(from: cursor)
        var i = cursor
        while i < lineEnd, Self.pairs[chars[i]] == nil, Self.closers[chars[i]] == nil {
            i += 1
        }
        guard i < chars.count else { return nil }
        if let close = Self.pairs[chars[i]] {
            var depth = 0
            for j in i ..< chars.count {
                if chars[j] == chars[i] {
                    depth += 1
                }
                if chars[j] == close {
                    depth -= 1; if depth == 0 {
                        return j
                    }
                }
            }
        } else if let open = Self.closers[chars[i]] {
            var depth = 0
            for j in stride(from: i, through: 0, by: -1) {
                if chars[j] == chars[i] {
                    depth += 1
                }
                if chars[j] == open {
                    depth -= 1; if depth == 0 {
                        return j
                    }
                }
            }
        }
        return nil
    }

    private enum Class: Equatable { case blank, word, punct }

    private func cls(_ c: Character, big: Bool) -> Class {
        if c.isWhitespace || c.isNewline {
            return .blank
        }
        if big {
            return .word
        }
        return (c.isLetter || c.isNumber || c == "_") ? .word : .punct
    }

    private func wordForward(from start: Int, big: Bool, _ buffer: Draft.Buffer) -> Int {
        let chars = buffer.characters
        var i = start
        guard i < chars.count else { return i }
        let first = cls(chars[i], big: big)
        if first != .blank {
            while i < chars.count, cls(chars[i], big: big) == first {
                i += 1
            }
        }
        while i < chars.count, cls(chars[i], big: big) == .blank {
            if chars[i] == "\n", i + 1 < chars.count, chars[i + 1] == "\n" {
                return i + 1
            }
            i += 1
        }
        return i
    }

    private func wordBack(from start: Int, big: Bool, _ buffer: Draft.Buffer) -> Int {
        let chars = buffer.characters
        var i = start
        while i > 0, cls(chars[i - 1], big: big) == .blank {
            i -= 1
        }
        guard i > 0 else { return 0 }
        let first = cls(chars[i - 1], big: big)
        while i > 0, cls(chars[i - 1], big: big) == first {
            i -= 1
        }
        return i
    }

    private func wordEnd(from start: Int, big: Bool, _ buffer: Draft.Buffer) -> Int {
        let chars = buffer.characters
        var i = min(start + 1, chars.count)
        while i < chars.count, cls(chars[i], big: big) == .blank {
            i += 1
        }
        guard i < chars.count else { return max(0, chars.count - 1) }
        let first = cls(chars[i], big: big)
        while i + 1 < chars.count, cls(chars[i + 1], big: big) == first {
            i += 1
        }
        return i
    }

    private func firstNonBlank(_ buffer: Draft.Buffer, from index: Int) -> Int {
        var i = buffer.lineStart(from: index)
        let end = buffer.lineEnd(from: index)
        while i < end, buffer.characters[i].isWhitespace {
            i += 1
        }
        return i
    }

    private func navigableBefore(_ index: Int, after cursor: Int, _ chars: [Character]) -> Int? {
        var i = index - 1
        while i > cursor, chars[i] == "\n" {
            i -= 1
        }
        return i > cursor ? i : nil
    }

    private func navigableAfter(_ index: Int, before cursor: Int, _ chars: [Character]) -> Int? {
        var i = index + 1
        while i < cursor, chars[i] == "\n" {
            i += 1
        }
        return i < cursor ? i : nil
    }

    private mutating func resolveAwaited(_ kind: Character, _ c: Character, _ buffer: inout Draft.Buffer) -> [Effect] {
        switch kind {
        case "f", "t", "F", "T":
            lastFind = (kind, c)
            return applyMotion(.find(kind, c, adjacent: op != nil && "tT".contains(kind)), &buffer, pasteboard: { nil })
        case "r":
            let n = count ?? 1
            count = nil
            guard buffer.cursor + n <= buffer.lineEnd(from: buffer.cursor) else { return [] }
            snapshot(buffer)
            let replacement = String(repeating: String(c), count: n)
            buffer.replace(buffer.cursor ..< buffer.cursor + n, with: replacement)
            buffer.setCursor(buffer.cursor - 1)
            noteChange()
            return []
        default:
            return []
        }
    }

    private mutating func applyTextObject(kind: Character, _ c: Character, _ buffer: inout Draft.Buffer,
                                          pasteboard: () -> String?) -> [Effect]
    {
        let inner = kind == "i"
        guard let range = textObject(c, inner: inner, buffer) else { clearPending(); return [] }
        if let pending = op {
            op = nil; opCount = nil; count = nil
            let keepsLine = pending == "c" && "ps".contains(c) && !range.isEmpty
                && buffer.characters[range.upperBound - 1] == "\n" && !takesTheLastLine(range, inner: inner, buffer)
            let taken = keepsLine ? range.lowerBound ..< range.upperBound - 1 : range
            return operate(pending, .range(taken), &buffer, pasteboard: pasteboard)
        }
        if case .visual = mode {
            visualAnchor = range.lowerBound
            buffer.setCursor(max(range.lowerBound, range.upperBound - 1))
            return []
        }
        return []
    }

    private func takesTheLastLine(_ range: Range<Int>, inner: Bool, _ buffer: Draft.Buffer) -> Bool {
        guard range.upperBound == buffer.count else { return false }
        return buffer.lineIsBlank(at: range.upperBound - 1) || (!inner && !buffer.lineIsBlank(at: buffer.cursor))
    }

    private func linesAlike(at place: Int, _ buffer: Draft.Buffer) -> Range<Int> {
        let blank = buffer.lineIsBlank(at: place)
        var a = buffer.lineStart(from: place)
        var b = buffer.lineEnd(from: place)
        while a > 0, buffer.lineIsBlank(at: a - 1) == blank {
            a = buffer.lineStart(from: a - 1)
        }
        while b + 1 < buffer.count, buffer.lineIsBlank(at: b + 1) == blank {
            b = buffer.lineEnd(from: b + 1)
        }
        return a ..< b
    }

    private func textObject(_ c: Character, inner: Bool, _ buffer: Draft.Buffer) -> Range<Int>? {
        let chars = buffer.characters
        let cursor = min(buffer.cursor, max(0, chars.count - 1))
        guard !chars.isEmpty else { return nil }
        switch c {
        case "w", "W":
            let big = c == "W"
            let kind = cls(chars[cursor], big: big)
            var a = cursor, b = cursor
            while a > 0, cls(chars[a - 1], big: big) == kind, chars[a - 1] != "\n" {
                a -= 1
            }
            while b + 1 < chars.count, cls(chars[b + 1], big: big) == kind, chars[b + 1] != "\n" {
                b += 1
            }
            var range = a ..< b + 1
            if !inner {
                var end = range.upperBound
                while end < chars.count, chars[end] == " " {
                    end += 1
                }
                if end > range.upperBound {
                    range = range.lowerBound ..< end
                } else {
                    var start = range.lowerBound
                    while start > 0, chars[start - 1] == " " {
                        start -= 1
                    }
                    range = start ..< range.upperBound
                }
            }
            return range
        case "s":
            let place = min(buffer.cursor, chars.count)
            if buffer.lineIsBlank(at: place) {
                return textObject("p", inner: inner, buffer)
            }
            let paragraph = linesAlike(at: place, buffer)
            var a = cursor, b = cursor
            while a > paragraph.lowerBound, !".!?".contains(chars[a - 1]) || (a < chars.count && !chars[a].isWhitespace) {
                a -= 1
            }
            while a < paragraph.upperBound, chars[a].isWhitespace {
                a += 1
            }
            while b < paragraph.upperBound, !".!?".contains(chars[b]) {
                b += 1
            }
            var end = max(a, min(paragraph.upperBound, b + 1))
            if !inner {
                while end < chars.count, chars[end] == " " {
                    end += 1
                }
            }
            return a ..< end
        case "p":
            let place = min(buffer.cursor, chars.count)
            let blank = buffer.lineIsBlank(at: place)
            let lines = linesAlike(at: place, buffer)
            var end = min(chars.count, lines.upperBound + 1)
            if !inner {
                while end < chars.count, buffer.lineIsBlank(at: end) != blank {
                    end = min(chars.count, buffer.lineEnd(from: end) + 1)
                }
            }
            return lines.lowerBound ..< end
        case "\"", "'", "`":
            return quotePair(c, inner: inner, buffer, at: cursor)
        case "q":
            let kinds: [Character] = ["\"", "'", "`"]
            return nearestObject(of: kinds.compactMap { quotePair($0, inner: inner, buffer, at: cursor) },
                                 to: cursor)
        case "b":
            let pairs: [(Character, Character)] = [("(", ")"), ("[", "]"), ("{", "}")]
            let enclosing = pairs.compactMap {
                enclosingPair(open: $0.0, close: $0.1, inner: inner, chars, at: cursor)
            }
            if let best = nearestObject(of: enclosing, to: cursor) {
                return best
            }
            return nearestObject(of: pairs.compactMap {
                aheadPair(open: $0.0, close: $0.1, inner: inner, chars, from: cursor)
            }, to: cursor)
        case "(", ")", "[", "]", "{", "}", "B", "<", ">":
            let (openChar, closeChar): (Character, Character)
            switch c {
            case "(", ")": (openChar, closeChar) = ("(", ")")
            case "[", "]": (openChar, closeChar) = ("[", "]")
            case "{", "}", "B": (openChar, closeChar) = ("{", "}")
            default: (openChar, closeChar) = ("<", ">")
            }
            return enclosingPair(open: openChar, close: closeChar, inner: inner, chars, at: cursor)
        default:
            return nil
        }
    }

    private func quotePair(_ quote: Character, inner: Bool, _ buffer: Draft.Buffer, at cursor: Int) -> Range<Int>? {
        let chars = buffer.characters
        let line = buffer.lineStart(from: cursor) ..< buffer.lineEnd(from: cursor)
        let quotes = line.filter { chars[$0] == quote }
        guard quotes.count >= 2 else { return nil }
        var open: Int?, close: Int?
        for pair in stride(from: 0, to: quotes.count - 1, by: 2) {
            if quotes[pair] <= cursor, cursor <= quotes[pair + 1] {
                open = quotes[pair]; close = quotes[pair + 1]
            }
        }
        if open == nil, let first = quotes.first(where: { $0 > cursor }),
           let index = quotes.firstIndex(of: first), index + 1 < quotes.count
        {
            open = quotes[index]; close = quotes[index + 1]
        }
        guard let o = open, let k = close else { return nil }
        return inner ? o + 1 ..< k : o ..< k + 1
    }

    private func enclosingPair(open openChar: Character, close closeChar: Character,
                               inner: Bool, _ chars: [Character], at cursor: Int) -> Range<Int>?
    {
        var depth = 0
        var o: Int?
        var i = cursor
        while i >= 0 {
            if chars[i] == closeChar, i != cursor {
                depth += 1
            }
            if chars[i] == openChar {
                if depth == 0 {
                    o = i; break
                }
                depth -= 1
            }
            i -= 1
        }
        guard let open = o else { return nil }
        depth = 0
        var k: Int?
        for j in open + 1 ..< chars.count {
            if chars[j] == openChar {
                depth += 1
            }
            if chars[j] == closeChar {
                if depth == 0 {
                    k = j; break
                }
                depth -= 1
            }
        }
        guard let close = k else { return nil }
        return inner ? open + 1 ..< close : open ..< close + 1
    }

    private func aheadPair(open openChar: Character, close closeChar: Character,
                           inner: Bool, _ chars: [Character], from cursor: Int) -> Range<Int>?
    {
        guard cursor < chars.count,
              let o = (cursor ..< chars.count).first(where: { chars[$0] == openChar }) else { return nil }
        var depth = 0
        for j in (o + 1) ..< chars.count {
            if chars[j] == openChar {
                depth += 1
            }
            if chars[j] == closeChar {
                if depth == 0 {
                    return inner ? o + 1 ..< j : o ..< j + 1
                }
                depth -= 1
            }
        }
        return nil
    }

    private func nearestObject(of candidates: [Range<Int>], to cursor: Int) -> Range<Int>? {
        let covering = candidates.filter { $0.lowerBound <= cursor && cursor < max($0.upperBound, $0.lowerBound + 1) }
        if let best = covering.filter({ !$0.isEmpty }).min(by: { $0.count < $1.count }) {
            return best
        }
        return candidates.filter { $0.lowerBound > cursor }.min { $0.lowerBound < $1.lowerBound }
            ?? covering.first
            ?? candidates.first
    }

    private mutating func operate(_ op: Character, _ span: Span, _ buffer: inout Draft.Buffer,
                                  pasteboard _: () -> String?) -> [Effect]
    {
        let chars = buffer.characters
        var range: Range<Int>
        var linewise = false
        switch span {
        case let .range(r):
            range = r
        case let .chars(n):
            let end = min(buffer.lineEnd(from: buffer.cursor), buffer.cursor + n)
            range = buffer.cursor ..< end
        case let .charsBack(n):
            let start = max(buffer.lineStart(from: buffer.cursor), buffer.cursor - n)
            range = start ..< buffer.cursor
        case .toLineEnd:
            range = buffer.cursor ..< buffer.lineEnd(from: buffer.cursor)
        case let .lines(n):
            linewise = true
            var end = buffer.lineEnd(from: buffer.cursor)
            for _ in 1 ..< max(1, n) {
                guard end < chars.count else { break }
                end = buffer.lineEnd(from: end + 1)
            }
            range = buffer.lineStart(from: buffer.cursor) ..< end
        case let .lineRange(r):
            linewise = true
            range = r
        }
        if op == "s" {
            wrapRange = range
            return []
        }
        if range.isEmpty, !linewise, op != "c" {
            return []
        }

        switch op {
        case "y":
            var text = buffer.slice(range)
            if linewise {
                text += "\n"
            }
            buffer.setCursor(range.lowerBound)
            clampNormal(&buffer)
            return [.yank(text)]
        case "d":
            snapshot(buffer)
            if linewise {
                delete(range, linewise: true, &buffer)
            } else {
                buffer.replace(range, with: "")
                buffer.setCursor(range.lowerBound)
            }
            clampNormal(&buffer)
            noteChange()
            return []
        default:
            snapshot(buffer)
            if linewise {
                let start = firstNonBlank(buffer, from: range.lowerBound)
                let indent = start > range.lowerBound ? range.lowerBound ..< start : nil
                buffer.replace(range, with: indent.map { buffer.slice($0) } ?? "")
            } else {
                buffer.replace(range, with: "")
            }
            return enterInsert(&buffer, snapshotTaken: true)
        }
    }

    private mutating func delete(_ range: Range<Int>, linewise: Bool, _ buffer: inout Draft.Buffer) {
        guard linewise else {
            buffer.replace(range, with: "")
            buffer.setCursor(range.lowerBound)
            return
        }
        var lower = range.lowerBound
        var upper = range.upperBound
        if upper < buffer.count, buffer.characters[upper] == "\n" {
            upper += 1
        } else if lower > 0 {
            lower -= 1
        }
        buffer.replace(lower ..< upper, with: "")
        buffer.setCursor(firstNonBlank(buffer, from: min(lower, max(0, buffer.count - 1))))
    }

    private func lineRange(covering range: Range<Int>, _ buffer: Draft.Buffer, keepNewline _: Bool = false) -> Range<Int> {
        let start = buffer.lineStart(from: range.lowerBound)
        let end = buffer.lineEnd(from: max(range.lowerBound, range.upperBound - 1))
        return start ..< end
    }

    private mutating func join(_ buffer: inout Draft.Buffer) {
        let end = buffer.lineEnd(from: buffer.cursor)
        guard end < buffer.count else { return }
        var next = end + 1
        while next < buffer.count, buffer.characters[next] == " " {
            next += 1
        }
        let needsSpace = end > 0 && !buffer.characters[end - 1].isWhitespace && next < buffer.count
            && buffer.characters[next] != "\n" && !")".contains(buffer.characters[next])
        buffer.replace(end ..< next, with: needsSpace ? " " : "")
        buffer.setCursor(max(0, min(end, buffer.count - 1)))
    }

    private mutating func put(_ text: String, after: Bool, _ buffer: inout Draft.Buffer) {
        if text.hasSuffix("\n") {
            let body = String(text.dropLast())
            if after {
                let end = buffer.lineEnd(from: buffer.cursor)
                let atEnd = end >= buffer.count
                buffer.replace(end ..< end, with: (atEnd ? "\n" : "\n") + body + (atEnd ? "" : ""))
                let start = end + 1
                buffer.setCursor(firstNonBlank(buffer, from: start))
            } else {
                let start = buffer.lineStart(from: buffer.cursor)
                buffer.replace(start ..< start, with: body + "\n")
                buffer.setCursor(firstNonBlank(buffer, from: start))
            }
        } else {
            let onText = buffer.cursor < buffer.count && buffer.characters[buffer.cursor] != "\n"
            let at = after && onText ? buffer.cursor + 1 : buffer.cursor
            buffer.replace(at ..< at, with: text)
            buffer.setCursor(max(at, buffer.cursor - 1))
        }
    }

    private var visualInsertOpen = false

    private mutating func enterInsert(_ buffer: inout Draft.Buffer, snapshotTaken: Bool = false) -> [Effect] {
        if !snapshotTaken {
            snapshot(buffer)
        }
        if !replaying {
            visualInsertOpen = inVisualChange
            if !inVisualChange {
                lastVisual = nil
            }
        }
        mode = .insert
        insertOpen = true
        inserted = []
        changed = true
        return [.enterInsert]
    }

    private mutating func spell(_ prefix: Character, _ c: Character, _ buffer: inout Draft.Buffer) -> [Effect] {
        count = nil
        guard op == nil else { clearPending(); return [] }
        let marks = spellMarks.enumerated().sorted { $0.element.lowerBound < $1.element.lowerBound }
        switch (prefix, c) {
        case ("]", "s"), ("[", "s"):
            guard !marks.isEmpty else { return [.flash("⌂ nothing marked")] }
            let forward = prefix == "]"
            let target = forward
                ? (marks.first { $0.element.lowerBound > buffer.cursor } ?? marks[0])
                : (marks.last { $0.element.lowerBound < buffer.cursor } ?? marks[marks.count - 1])
            buffer.setCursor(target.element.lowerBound)
            return []
        case ("z", "="), ("z", "g"):
            guard let under = spellMarks.firstIndex(where: { $0.contains(buffer.cursor) }) else {
                return [.flash("⌂ no mark under the cursor")]
            }
            return [c == "=" ? .spellFix(under) : .spellKeep(under)]
        case ("z", "o"): return [.view(whole: true)]
        case ("z", "c"): return [.view(whole: false)]
        default:
            clearPending()
            return []
        }
    }

    static let coerceStyles: [Character: CodeNames.Style] = [
        "c": .camel, "p": .pascal, "m": .pascal, "s": .snake, "_": .snake, "-": .kebab, "u": .upperSnake, " ": .words,
    ]

    private mutating func coerce(to style: CodeNames.Style, words n: Int, _ buffer: inout Draft.Buffer) -> [Effect] {
        let range: Range<Int>
        if let selection = selection(in: buffer) {
            range = selection
        } else {
            let chars = buffer.characters
            guard buffer.cursor < chars.count, !chars[buffer.cursor].isWhitespace else { return [] }
            var start = buffer.cursor
            while start > 0, !chars[start - 1].isWhitespace {
                start -= 1
            }
            var end = start
            var words = 0
            while end < chars.count, words < max(1, n) {
                while end < chars.count, !chars[end].isWhitespace {
                    end += 1
                }
                words += 1
                if words < n {
                    var next = end
                    while next < chars.count, chars[next] == " " {
                        next += 1
                    }
                    guard next < chars.count, !chars[next].isNewline else { break }
                    end = next
                }
            }
            range = start ..< end
        }
        var lower = range.lowerBound, upper = range.upperBound
        let chars = buffer.characters
        let edge: Set<Character> = [",", ";", ":", "!", "?", "(", ")", "\"", "'", "`"]
        while lower < upper, edge.contains(chars[lower]) {
            lower += 1
        }
        while upper > lower, edge.contains(chars[upper - 1]) {
            upper -= 1
        }
        if upper > lower, chars[upper - 1] == "." {
            upper -= 1
        }
        guard upper > lower else { return [] }
        let text = buffer.slice(lower ..< upper)
        let restyled = CodeNames.restyled(text, as: style, isWord: isWord)
        if case .visual = mode {
            mode = .normal
        }
        guard restyled != text else { clampNormal(&buffer); return [] }
        snapshot(buffer)
        buffer.replace(lower ..< upper, with: restyled)
        buffer.setCursor(lower)
        clampNormal(&buffer)
        noteChange()
        return []
    }

    private static let undoCharBudget = 2_000_000

    private mutating func snapshot(_ buffer: Draft.Buffer) {
        undoStack.append(Snapshot(characters: buffer.characters, cursor: buffer.cursor))
        if undoStack.count > Self.historyCap {
            undoStack.removeFirst()
        }
        var totalChars = undoStack.reduce(0) { $0 + $1.characters.count }
        while undoStack.count > 2, totalChars > Self.undoCharBudget {
            totalChars -= undoStack.removeFirst().characters.count
        }
        redoStack = []
    }

    private mutating func undo(_ buffer: inout Draft.Buffer) -> [Effect] {
        guard let last = undoStack.popLast() else { return [.flash("⌂ nothing to undo")] }
        redoStack.append(Snapshot(characters: buffer.characters, cursor: buffer.cursor))
        buffer.restore(characters: last.characters, cursor: last.cursor)
        clampNormal(&buffer)
        return []
    }

    private mutating func redo(_ buffer: inout Draft.Buffer) -> [Effect] {
        guard let next = redoStack.popLast() else { return [.flash("⌂ nothing to redo")] }
        undoStack.append(Snapshot(characters: buffer.characters, cursor: buffer.cursor))
        buffer.restore(characters: next.characters, cursor: next.cursor)
        clampNormal(&buffer)
        return []
    }

    private mutating func noteChange() {
        changed = true
        guard !replaying else { return }
        if inVisualChange {
            lastChange = []
        } else {
            lastChange = recording
            lastVisual = nil
        }
        recording = []
    }

    private mutating func repeatLast(_ buffer: inout Draft.Buffer, pasteboard: () -> String?, times: Int) -> [Effect] {
        if let visual = lastVisual, lastChange.isEmpty {
            replaying = true
            defer { replaying = false; recording = [] }
            var effects: [Effect] = []
            for _ in 0 ..< times {
                if buffer.count >= Self.sizeCap {
                    break
                }
                mode = .visual(line: visual.line)
                visualAnchor = buffer.cursor
                if visual.line {
                    for _ in 1 ..< max(1, visual.length) {
                        buffer.moveDown()
                    }
                } else {
                    buffer.setCursor(min(max(0, buffer.count - 1), buffer.cursor + max(0, visual.length - 1)))
                }
                effects = visualCommand(visual.op, &buffer, pasteboard: pasteboard)
                if mode == .insert {
                    for k in lastVisualInsert {
                        switch k {
                        case .delete: buffer.deleteBackward()
                        case let .char(c): buffer.type(String(c))
                        default: break
                        }
                    }
                    leaveInsert(&buffer)
                }
            }
            return effects.filter { $0 != .enterInsert }
        }
        let keys = lastChange
        guard !keys.isEmpty else { return [] }
        replaying = true
        defer { replaying = false; recording = [] }
        var effects: [Effect] = []
        for _ in 0 ..< times {
            if buffer.count >= Self.sizeCap {
                break
            }
            for k in keys {
                if mode == .insert {
                    switch k {
                    case .escape: leaveInsert(&buffer)
                    case .delete: buffer.deleteBackward()
                    case let .char(c): buffer.type(String(c))
                    default: break
                    }
                } else {
                    effects = key(k, buffer: &buffer, pasteboard: pasteboard)
                }
            }
            if mode == .insert {
                leaveInsert(&buffer)
            }
        }
        return effects.filter { $0 != .enterInsert }
    }

    private mutating func resolveSurround(_ c: Character, _ buffer: inout Draft.Buffer) -> [Effect] {
        if let range = wrapRange {
            wrapRange = nil
            wrap(range, with: c, &buffer)
            return []
        }
        switch surround {
        case "s":
            surround = nil
            switch c {
            case "a":
                if case .visual = mode, let selection = selection(in: buffer) {
                    mode = .normal
                    wrapRange = selection
                } else {
                    op = "s"
                }
            case "d", "r":
                surround = c
            default:
                clearPending()
            }
        case "d":
            surround = nil
            deleteSurround(c, &buffer)
        case "r" where surroundFrom == nil:
            surroundFrom = c
        case "r":
            let from = surroundFrom!
            surroundFrom = nil
            surround = nil
            replaceSurround(from, with: c, &buffer)
        default:
            clearPending()
        }
        return []
    }

    private static func delimiters(for c: Character) -> (open: String, close: String)? {
        switch c {
        case "(": ("( ", " )")
        case ")", "b": ("(", ")")
        case "[": ("[ ", " ]")
        case "]": ("[", "]")
        case "{": ("{ ", " }")
        case "}", "B": ("{", "}")
        case "<", ">": ("<", ">")
        case "\"", "q": ("\"", "\"")
        case "'": ("'", "'")
        case "`": ("`", "`")
        case " ": (" ", " ")
        default: nil
        }
    }

    private static func objectKey(for c: Character) -> Character? {
        switch c {
        case "(", ")": "("
        case "[", "]": "["
        case "{", "}", "B": "{"
        case "<", ">": "<"
        case "\"", "'", "`", "q", "b": c
        default: nil
        }
    }

    private mutating func wrap(_ range: Range<Int>, with c: Character, _ buffer: inout Draft.Buffer) {
        guard let (open, close) = Self.delimiters(for: c),
              range.lowerBound >= 0, range.upperBound <= buffer.count else { clearPending(); return }
        snapshot(buffer)
        buffer.replace(range.upperBound ..< range.upperBound, with: close)
        buffer.replace(range.lowerBound ..< range.lowerBound, with: open)
        buffer.setCursor(range.lowerBound)
        clampNormal(&buffer)
        noteChange()
    }

    private mutating func deleteSurround(_ c: Character, _ buffer: inout Draft.Buffer) {
        guard let key = Self.objectKey(for: c),
              let range = textObject(key, inner: false, buffer), range.count >= 2 else { return }
        snapshot(buffer)
        buffer.replace(range.upperBound - 1 ..< range.upperBound, with: "")
        buffer.replace(range.lowerBound ..< range.lowerBound + 1, with: "")
        buffer.setCursor(range.lowerBound)
        clampNormal(&buffer)
        noteChange()
    }

    private mutating func replaceSurround(_ from: Character, with to: Character, _ buffer: inout Draft.Buffer) {
        guard let key = Self.objectKey(for: from),
              let (open, close) = Self.delimiters(for: to),
              let range = textObject(key, inner: false, buffer), range.count >= 2 else { return }
        snapshot(buffer)
        buffer.replace(range.upperBound - 1 ..< range.upperBound, with: close)
        buffer.replace(range.lowerBound ..< range.lowerBound + 1, with: open)
        buffer.setCursor(range.lowerBound)
        clampNormal(&buffer)
        noteChange()
    }

    public mutating func cutSelection(_ buffer: inout Draft.Buffer) {
        guard case .visual = mode else { return }
        clearPending()
        _ = key(.char("d"), buffer: &buffer, pasteboard: { nil })
    }

    private mutating func clearPending() {
        count = nil; op = nil; opCount = nil; awaiting = nil; pendingG = false; pendingObject = nil; pendingSpell = nil
        pendingCoerce = nil
        surround = nil; surroundFrom = nil; wrapRange = nil
        recording = []
    }

    private mutating func clampNormal(_ buffer: inout Draft.Buffer) {
        guard mode != .insert, buffer.count > 0 else { return }
        let end = buffer.lineEnd(from: buffer.cursor)
        let start = buffer.lineStart(from: buffer.cursor)
        if buffer.cursor >= end, end > start {
            buffer.setCursor(end - 1)
        }
    }
}

public extension Draft.Buffer {
    func lineIndex(of index: Int) -> Int {
        var line = 0
        for i in 0 ..< min(index, characters.count) where characters[i] == "\n" {
            line += 1
        }
        return line
    }

    func lineStartOfLine(_ number: Int) -> Int {
        var line = 0
        var i = 0
        while line < number, i < characters.count {
            if characters[i] == "\n" {
                line += 1
            }
            i += 1
        }
        return lineStart(from: i)
    }

    func lineIsBlank(at index: Int) -> Bool {
        let start = lineStart(from: index), end = lineEnd(from: index)
        return characters[start ..< end].allSatisfy(\.isWhitespace)
    }
}
