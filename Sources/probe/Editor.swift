import AppKit
import LodestarCore
import LodestarLanguage
import LodestarRecords
import LodestarWindows
import NaturalLanguage
import Stoic
import StoicProcess
import StoicTime
import Synchronization
import Vision

func runEditor(_ args: inout [String]) {
    requireTrust()
    guard !args.isEmpty else { fail("usage: probe editor survey | field <app> [flags] | undo <app> [flags]") }
    switch args.removeFirst() {
    case "survey": editorSurvey(&args)
    case "field": editorField(&args)
    case "undo": editorUndo(&args)
    case "residency": editorResidency(&args)
    case "bench": editorBench(&args)
    case "cost": editorCost(&args)
    case "gec": editorGEC(&args)
    case let other: fail("probe editor: unknown subcommand '\(other)'")
    }
}

var showsContents: Bool {
    get { showsContentsSlot.withLock { $0 } }
    set { showsContentsSlot.withLock { $0 = newValue } }
}

private let showsContentsSlot = Mutex(false)
func shown(_ text: String) -> String {
    showsContents || (text.hasPrefix("Lodestar probe") && (text as NSString).length < 200)
        ? text.prefix(90).debugDescription
        : "\((text as NSString).length) chars\(text.contains("Lodestar probe") ? ", probe text present" : "")"
}

private let editableRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"]
let editorProbeText = "Lodestar probe: Their going to recieve the files from Ghostty tomorrow, its fine."

private func settable(_ element: AXUIElement, _ attribute: String) -> Bool {
    var flag: DarwinBoolean = false
    guard AXUIElementIsAttributeSettable(element, attribute as CFString, &flag) == .success else { return false }
    return flag.boolValue
}

private func parameterized(_ element: AXUIElement, _ attribute: String, _ location: Int, _ length: Int) -> CFTypeRef? {
    var range = CFRange(location: location, length: length)
    guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
    var out: CFTypeRef?
    guard AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString, parameter, &out) == .success
    else { return nil }
    return out
}

private func bounds(_ element: AXUIElement, _ range: NSRange) -> CGRect? {
    guard let raw = parameterized(element, kAXBoundsForRangeParameterizedAttribute as String,
                                  range.location, range.length),
        CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    var rect = CGRect.zero
    guard AXValueGetValue(raw as! AXValue, .cgRect, &rect) else { return nil }
    return rect
}

private func selectedRange(_ element: AXUIElement) -> CFRange? {
    guard let raw = AX.copy(element, kAXSelectedTextRangeAttribute as String),
          CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    var range = CFRange()
    guard AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return nil }
    return range
}

private func visibleRange(_ element: AXUIElement) -> CFRange? {
    guard let raw = AX.copy(element, kAXVisibleCharacterRangeAttribute as String),
          CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    var range = CFRange()
    guard AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return nil }
    return range
}

@discardableResult
private func select(_ element: AXUIElement, _ range: NSRange) -> AXError {
    var cf = CFRange(location: range.location, length: range.length)
    guard let value = AXValueCreate(.cfRange, &cf) else { return .failure }
    return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value)
}

private func fontRuns(_ element: AXUIElement, length: Int) -> [(NSRange, String)]? {
    guard length > 0,
          let raw = parameterized(element, kAXAttributedStringForRangeParameterizedAttribute as String, 0, length),
          CFGetTypeID(raw) == CFAttributedStringGetTypeID() else { return nil }
    let attributed = raw as! NSAttributedString
    var runs: [(NSRange, String)] = []
    attributed.enumerateAttribute(NSAttributedString.Key("AXFont"),
                                  in: NSRange(location: 0, length: attributed.length))
    { value, range, _ in
        let name = (value as? [String: Any])?["AXFontName"] as? String ?? "–"
        runs.append((range, name))
    }
    return runs
}

private func fontName(at location: Int, in runs: [(NSRange, String)]?) -> String {
    runs?.first { NSLocationInRange(location, $0.0) }?.1 ?? "–"
}

private func parameterized(_ element: AXUIElement, _ attribute: String, _ parameter: CFTypeRef) -> CFTypeRef? {
    var out: CFTypeRef?
    guard AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString, parameter, &out) == .success
    else { return nil }
    return out
}

private func markerWords(_ element: AXUIElement, limit: Int = 200) -> [(String, CGRect?)] {
    guard let whole = parameterized(element, "AXTextMarkerRangeForUIElement", element),
          CFGetTypeID(whole) == AXTextMarkerRangeGetTypeID() else { return [] }
    let range = whole as! AXTextMarkerRange
    let end = AXTextMarkerRangeCopyEndMarker(range)
    var cursor: CFTypeRef = AXTextMarkerRangeCopyStartMarker(range)
    var words: [(String, CGRect?)] = []
    let own = (AX.string(element, kAXValueAttribute as String) ?? "") as NSString
    var searchFrom = 0
    while words.count < limit {
        guard let wordEnd = parameterized(element, "AXNextWordEndTextMarkerForTextMarker", cursor),
              !CFEqual(wordEnd, cursor),
              let wordStart = parameterized(element, "AXPreviousWordStartTextMarkerForTextMarker", wordEnd),
              let span = parameterized(element, "AXTextMarkerRangeForUnorderedTextMarkers", [wordStart, wordEnd] as CFArray)
        else { break }
        let text = parameterized(element, "AXStringForTextMarkerRange", span) as? String ?? ""
        var rect: CGRect?
        if let raw = parameterized(element, "AXBoundsForTextMarkerRange", span), CFGetTypeID(raw) == AXValueGetTypeID() {
            var r = CGRect.zero
            if AXValueGetValue(raw as! AXValue, .cgRect, &r) {
                rect = r
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let found = own.range(of: trimmed, range: NSRange(location: searchFrom, length: own.length - searchFrom))
            guard found.location != NSNotFound else { break }
            searchFrom = found.location + found.length
            words.append((text, rect))
        }
        cursor = wordEnd
        if CFEqual(wordEnd, end) {
            break
        }
    }
    return words
}

private func hitTestWords(_ element: AXUIElement, line: CGRect, text: NSString) -> [(String, CGRect?)] {
    guard let whole = parameterized(element, "AXTextMarkerRangeForUIElement", element),
          CFGetTypeID(whole) == AXTextMarkerRangeGetTypeID() else { return [] }
    let start = AXTextMarkerRangeCopyStartMarker(whole as! AXTextMarkerRange)
    var edges: [Int: CGFloat] = [:]
    var x = line.minX
    let y = line.midY
    while x <= line.maxX + 2 {
        var point = CGPoint(x: x, y: y)
        if let value = AXValueCreate(.cgPoint, &point),
           let marker = parameterized(element, "AXTextMarkerForPosition", value),
           let span = parameterized(element, "AXTextMarkerRangeForUnorderedTextMarkers", [start, marker] as CFArray),
           let length = parameterized(element, "AXLengthForTextMarkerRange", span) as? Int,
           edges[length] == nil
        {
            edges[length] = x
        }
        x += 2
    }
    var words: [(String, CGRect?)] = []
    text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byWords) { word, range, _, _ in
        guard let word else { return }
        let left = edges.filter { $0.key >= range.location }.min { $0.key < $1.key }?.value
        let right = edges.filter { $0.key >= range.location + range.length }.min { $0.key < $1.key }?.value
        if let left, let right, right > left {
            words.append((word, CGRect(x: left, y: line.minY, width: right - left, height: line.height)))
        } else {
            words.append((word, nil))
        }
    }
    return words
}

private func nodeWords(_ element: AXUIElement, text: NSString) -> [(String, CGRect?)]? {
    var nodes: [(AXUIElement, NSString)] = []
    var budget = 400
    walk(element, budget: &budget) { node, role in
        if role == "AXStaticText", let value = AX.string(node, kAXValueAttribute as String), !value.isEmpty {
            nodes.append((node, value as NSString))
        }
        return true
    }
    guard !nodes.isEmpty else { return nil }
    var placed: [(AXUIElement, NSRange)] = []
    var searchFrom = 0
    for (node, value) in nodes {
        let found = text.range(of: value as String, range: NSRange(location: searchFrom, length: text.length - searchFrom))
        guard found.location != NSNotFound else { continue }
        placed.append((node, found))
        searchFrom = found.location + found.length
    }
    var words: [(String, CGRect?)] = []
    text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byWords) { word, range, _, _ in
        guard let word else { return }
        guard let (node, span) = placed.first(where: { NSLocationInRange(range.location, $0.1) }),
              range.location + range.length <= span.location + span.length else { words.append((word, nil)); return }
        words.append((word, bounds(node, NSRange(location: range.location - span.location, length: range.length))))
    }
    return words
}

private func replaceRange(_ element: AXUIElement, _ range: NSRange, with text: String) -> Bool {
    var cf = CFRange(location: range.location, length: range.length)
    guard let value = AXValueCreate(.cfRange, &cf) else { return false }
    return parameterized(element, "AXReplaceRangeWithText", [value, text as CFString] as CFArray) != nil
        || (AX.string(element, kAXValueAttribute as String) ?? "").contains(text)
}

private func milliseconds(_ body: () -> Void) -> Double {
    let start = ContinuousClock.now
    body()
    return start.secondsElapsed * 1000
}

private func app(named name: String) -> (NSRunningApplication, AXUIElement) {
    guard let running = NSWorkspace.shared.runningApplications.first(where: {
        $0.activationPolicy == .regular && ($0.localizedName ?? "").localizedCaseInsensitiveContains(name)
    }) else { fail("no running app matching '\(name)'") }
    let element = AXUIElementCreateApplication(running.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 1.0)
    AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    usleep(400_000)
    return (running, element)
}

private func walk(_ element: AXUIElement, depth: Int = 0, budget: inout Int,
                  visit: (AXUIElement, String) -> Bool)
{
    guard depth <= 40, budget > 0 else { return }
    budget -= 1
    let role = AX.string(element, kAXRoleAttribute as String) ?? "?"
    if !visit(element, role) {
        budget = 0; return
    }
    guard let children = AX.elements(element, kAXChildrenAttribute as String) else { return }
    for child in children.prefix(80) {
        walk(child, depth: depth + 1, budget: &budget, visit: visit)
    }
}

private func editorSurvey(_ args: inout [String]) {
    let only = value(of: "--app", in: &args)
    print(String(format: "%-18@ %-12@ %-8@ %6@ %5@ %5@ %5@ %5@ %5@ %5@ %4@",
                 "app" as NSString, "role" as NSString, "subrole" as NSString, "chars" as NSString,
                 "read" as NSString, "setV" as NSString, "setR" as NSString, "setT" as NSString,
                 "rect" as NSString, "attr" as NSString, "vis" as NSString))
    for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
        let name = running.localizedName ?? "?"
        if let only, !name.localizedCaseInsensitiveContains(only) {
            continue
        }
        let application = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 1.0)
        AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        usleep(300_000)
        guard let windows = AX.elements(application, kAXWindowsAttribute as String) else { continue }
        var seen = 0
        var budget = 6000
        for window in windows.prefix(3) {
            walk(window, budget: &budget) { element, role in
                guard editableRoles.contains(role) else { return true }
                let subrole = AX.string(element, kAXSubroleAttribute as String) ?? "–"
                let chars = AX.int(element, kAXNumberOfCharactersAttribute as String) ?? -1
                let text = AX.string(element, kAXValueAttribute as String)
                let readable = text.map { ($0 as NSString).length == chars || chars < 0 } ?? false
                let rect = chars > 0 ? bounds(element, NSRange(location: 0, length: min(3, chars))) : nil
                let attributed = chars > 0 && parameterized(
                    element, kAXAttributedStringForRangeParameterizedAttribute as String, 0, min(3, chars),
                ) != nil
                print(String(format: "%-18@ %-12@ %-8@ %6d %5@ %5@ %5@ %5@ %5@ %5@ %4@",
                             String(name.prefix(18)) as NSString, role as NSString,
                             String(subrole.replacingOccurrences(of: "AX", with: "").prefix(8)) as NSString, chars,
                             (readable ? "yes" : "NO") as NSString,
                             (settable(element, kAXValueAttribute as String) ? "yes" : "no") as NSString,
                             (settable(element, kAXSelectedTextRangeAttribute as String) ? "yes" : "no") as NSString,
                             (settable(element, kAXSelectedTextAttribute as String) ? "yes" : "no") as NSString,
                             (chars > 0 ? ((rect?.width ?? 0) > 0 ? "yes" : "NO") : "–") as NSString,
                             (chars > 0 ? (attributed ? "yes" : "no") : "–") as NSString,
                             (visibleRange(element) != nil ? "yes" : "no") as NSString))
                seen += 1
                return seen < 12
            }
        }
    }
}

private final class NotificationLog {
    var seen: [(String, ContinuousClock.Instant)] = []
}

private func editorField(_ args: inout [String]) {
    let write = has("--write", in: &args)
    let undo = has("--undo", in: &args)
    let notify = has("--notify", in: &args)
    let long = has("--long", in: &args)
    let inPlace = has("--in-place", in: &args)
    let typeFix = has("--type", in: &args)
    let printRects = has("--rects", in: &args)
    let hold = has("--hold", in: &args)
    let typeWrite = has("--typewrite", in: &args)
    let perKey = has("--perkey", in: &args)
    let restoreCaret = has("--restore-caret", in: &args)
    let settleMs = value(of: "--settle", in: &args).flatMap(Int.init) ?? 200
    let marker = value(of: "--find", in: &args)
    let first = has("--first", in: &args)
    let placeholderMust = value(of: "--placeholder", in: &args)
    let identifier = value(of: "--ident", in: &args)
    let imagePath = value(of: "--image", in: &args)
    let text = value(of: "--text", in: &args) ?? editorProbeText
    let fix = value(of: "--fix", in: &args) ?? "recieve=receive"
    guard let appName = args.first else { fail("usage: probe editor field <app> [--find text] [--write] ...") }
    let (running, application) = app(named: appName)
    let name = running.localizedName ?? appName
    showsContents = ["TextEdit", "Brave Browser"].contains(name)

    var field: AXUIElement?
    if let marker {
        var budget = 8000
        if let windows = AX.elements(application, kAXWindowsAttribute as String) {
            for window in windows.prefix(12) where field == nil {
                walk(window, budget: &budget) { element, role in
                    guard editableRoles.contains(role),
                          (AX.string(element, kAXValueAttribute as String) ?? "").contains(marker) else { return true }
                    field = element
                    return false
                }
            }
        }
    } else if let identifier {
        var budget = 8000
        if let window = AX.element(application, kAXFocusedWindowAttribute as String) {
            walk(window, budget: &budget) { element, _ in
                guard AX.string(element, "AXIdentifier") == identifier else { return true }
                field = element
                return false
            }
        }
    } else if first {
        var budget = 8000
        if let window = AX.element(application, kAXFocusedWindowAttribute as String)
            ?? AX.elements(application, kAXWindowsAttribute as String)?.first
        {
            walk(window, budget: &budget) { element, role in
                guard role == "AXTextArea", settable(element, kAXValueAttribute as String) else { return true }
                if let placeholderMust {
                    let label = (AX.string(element, "AXPlaceholderValue") ?? "") + " " + (AX.string(element, kAXDescriptionAttribute as String) ?? "")
                    guard label.localizedCaseInsensitiveContains(placeholderMust) else { return true }
                }
                field = element
                return false
            }
        }
    } else if let focused = AX.element(application, kAXFocusedUIElementAttribute as String) {
        field = focused
    }
    guard let field else { fail("\(name): no field found\(marker.map { " holding '\($0)'" } ?? "")") }
    let role = AX.string(field, kAXRoleAttribute as String) ?? "?"
    let subrole = AX.string(field, kAXSubroleAttribute as String) ?? "–"
    let placeholder = AX.string(field, "AXPlaceholderValue") ?? AX.string(field, kAXDescriptionAttribute as String) ?? ""
    print("\(name) · \(role) \(subrole)\(placeholder.isEmpty ? "" : " · \"\(placeholder.prefix(60))\"")")
    if has("--dump", in: &args) {
        var names: CFArray?
        _ = AXUIElementCopyParameterizedAttributeNames(field, &names)
        print("parameterized: \(((names as? [String]) ?? []).joined(separator: " "))")
        var plain: CFArray?
        _ = AXUIElementCopyActionNames(field, &plain)
        print("actions: \(((plain as? [String]) ?? []).joined(separator: " "))")
        let length = AX.int(field, kAXNumberOfCharactersAttribute as String) ?? 0
        if length > 0, let raw = parameterized(field, kAXAttributedStringForRangeParameterizedAttribute as String, 0, length),
           CFGetTypeID(raw) == CFAttributedStringGetTypeID()
        {
            let attributed = raw as! NSAttributedString
            attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attrs, range, _ in
                let text = (attributed.string as NSString).substring(with: range)
                print("  run \(showsContents || text.contains("Lodestar") ? text.prefix(24).debugDescription : "\((text as NSString).length) chars"): \(attrs.keys.map(\.rawValue).sorted().joined(separator: ","))"
                    + (attrs[NSAttributedString.Key("AXFont")].map { " font=\($0)" }?.replacingOccurrences(of: "\n", with: " ") ?? ""))
            }
        }
        if let children = AX.elements(field, kAXChildrenAttribute as String) {
            print("children: \(children.prefix(8).map { AX.string($0, kAXRoleAttribute as String) ?? "?" }.joined(separator: " "))")
        }
    }
    if subrole == "AXSecureTextField" {
        print("secure field: value \(AX.string(field, kAXValueAttribute as String).map { "readable (\($0.count))" } ?? "unreadable") — the editor never reads these")
        return
    }

    let startedFront = NSWorkspace.shared.frontmostApplication
    if typeFix {
        bringForward(running)
        usleep(500_000)
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        usleep(250_000)
        print("focus: \(holdsFocus(field, pid: running.processIdentifier, explain: true) ? "the probe field holds it" : "NOT held — typing will be skipped")")
    }
    defer {
        if typeFix {
            bringForward(startedFront)
        }
    }

    var original = ""
    var readMs = milliseconds { original = AX.string(field, kAXValueAttribute as String) ?? "" }
    print(String(format: "read value: %d chars in %.1f ms", (original as NSString).length, readMs))

    func setText(_ value: String) -> String {
        var how = "AXValue"
        var error = AXError.success
        if !(typeWrite && typeFix) {
            error = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, value as CFString)
        }
        if !(typeWrite && typeFix), error != .success || (AX.string(field, kAXValueAttribute as String) ?? "") != value {
            how = "select-all + AXSelectedText"
            let length = AX.int(field, kAXNumberOfCharactersAttribute as String)
                ?? ((AX.string(field, kAXValueAttribute as String) ?? "") as NSString).length
            select(field, NSRange(location: 0, length: length))
            error = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, value as CFString)
        }
        var now = AX.string(field, kAXValueAttribute as String) ?? ""
        if now != value, typeFix, holdsFocus(field, pid: running.processIdentifier) {
            how = "⌘A + typed"
            postKey(0, flags: .maskCommand, to: running.processIdentifier)
            usleep(150_000)
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                postKey(51, flags: [], to: running.processIdentifier)
            } else if perKey {
                typeKeys(value, to: running.processIdentifier)
            } else {
                typeText(value, to: running.processIdentifier)
            }
            usleep(400_000)
            now = AX.string(field, kAXValueAttribute as String) ?? ""
            if now.trimmingCharacters(in: .whitespacesAndNewlines) == value {
                return how
            }
        }
        return now == value ? how : "FAILED (\(how), AXError \(error.rawValue), now \(shown(now)))"
    }

    var current = original
    if write {
        let body = long ? (1 ... 80).map { "Line \($0) of the long probe, recieve here." }.joined(separator: "\n") : text
        print("write probe text: \(setText(body))")
        usleep(typeWrite ? 1_500_000 : 300_000)
        current = AX.string(field, kAXValueAttribute as String) ?? ""
    }
    let ns = current as NSString
    guard ns.length > 0 else {
        print("field is empty — nothing to measure (use --write)")
        return
    }

    var words: [(String, NSRange)] = []
    ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byWords) { word, range, _, _ in
        if let word {
            words.append((word, range))
        }
    }
    if long {
        words = Array(words.suffix(12))
    }
    var rects: [CGRect?] = []
    var boundsMs: [Double] = []
    for (_, range) in words {
        var rect: CGRect?
        boundsMs.append(milliseconds { rect = bounds(field, range) })
        rects.append(rect)
    }
    var usable = rects.filter { ($0?.width ?? 0) > 0 && ($0?.height ?? 0) > 0 }.count
    var viaMarkers = false
    if usable == 0 {
        var marked: [(String, CGRect?)] = []
        let walkMs = milliseconds { marked = markerWords(field) }
        if !marked.isEmpty {
            viaMarkers = true
            words = marked.map { ($0.0, NSRange(location: NSNotFound, length: 0)) }
            rects = marked.map(\.1)
            usable = rects.filter { ($0?.width ?? 0) > 0 }.count
            print(String(format: "text markers: %d words walked in %.1f ms (%.2f ms per word)",
                         marked.count, walkMs, walkMs / Double(marked.count)))
            let distinct = Set(rects.compactMap { $0.map { "\($0)" } })
            if distinct.count == 1, marked.count > 1 {
                var byNode: [(String, CGRect?)]?
                let nodeMs = milliseconds { byNode = nodeWords(field, text: ns) }
                if let byNode {
                    words = byNode.map { ($0.0, NSRange(location: NSNotFound, length: 0)) }
                    rects = byNode.map(\.1)
                    usable = rects.filter { ($0?.width ?? 0) > 0 }.count
                    print(String(format: "every marker rect was the whole line → text nodes: %d/%d words placed in %.1f ms",
                                 usable, byNode.count, nodeMs))
                }
            }
            if false, let line = rects.first ?? nil, marked.count > 1 {
                var hit: [(String, CGRect?)] = []
                let hitMs = milliseconds { hit = hitTestWords(field, line: line, text: ns) }
                words = hit.map { ($0.0, NSRange(location: NSNotFound, length: 0)) }
                rects = hit.map(\.1)
                usable = rects.filter { ($0?.width ?? 0) > 0 }.count
                print(String(format: "every marker rect was the whole line → hit-testing: %d/%d words placed in %.1f ms",
                             usable, hit.count, hitMs))
            }
        }
    }
    if printRects {
        for ((word, _), rect) in zip(words, rects) {
            print("  \(word.padding(toLength: 12, withPad: " ", startingAt: 0)) \(rect.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "nil")")
        }
        let distinct = Set(rects.compactMap { $0.map { "\($0)" } }).count
        print("distinct rects: \(distinct) of \(rects.count)")
    }
    let mean = boundsMs.reduce(0, +) / Double(max(1, boundsMs.count))
    print(String(format: "word rects%@: %d/%d usable · %.2f ms mean, %.2f ms max per word (AXBoundsForRange)",
                 viaMarkers ? " via text markers" : "", usable, words.count, mean, boundsMs.max() ?? 0))

    let window = AX.element(field, kAXWindowAttribute as String)
    let windowFrame = window.flatMap { w -> CGRect? in
        guard let p = AX.point(w, kAXPositionAttribute as String),
              let s = AX.size(w, kAXSizeAttribute as String) else { return nil }
        return CGRect(origin: p, size: s)
    }
    if long, let last = rects.last ?? nil, let windowFrame {
        let vis = visibleRange(field)
        print("long text: last word rect \(Int(last.minX)),\(Int(last.minY)) \(windowFrame.intersects(last) ? "INSIDE" : "outside") the window"
            + " · visible range \(vis.map { "\($0.location)..<\($0.location + $0.length)" } ?? "unsupported")")
    }

    let fieldFrame: CGRect? = {
        guard let p = AX.point(field, kAXPositionAttribute as String),
              let z = AX.size(field, kAXSizeAttribute as String) else { return nil }
        return CGRect(origin: p, size: z)
    }()
    if let fieldFrame {
        let inside = rects.compactMap(\.self).filter { fieldFrame.insetBy(dx: -2, dy: -2).contains($0) }.count
        let vis = visibleRange(field)
        print("field frame \(Int(fieldFrame.width))×\(Int(fieldFrame.height)): \(inside)/\(rects.compactMap(\.self).count) word rects inside it"
            + " · visible character range \(vis.map { "\($0.location)..<\($0.location + $0.length)" } ?? "unsupported")")
    }
    if let window, let windowFrame, let id = windowID(of: window) {
        if !CGPreflightScreenCaptureAccess() {
            print("geometry check skipped: no Screen Recording permission for this shell")
        } else if let image = WindowCapture.image(.null, .optionIncludingWindow, id,
                                                  [.boundsIgnoreFraming, .bestResolution])
        {
            let scale = CGFloat(image.width) / windowFrame.width
            var matched = 0
            var checked = 0
            var misses: [String] = []
            for ((word, _), rect) in zip(words, rects) {
                guard let rect, rect.width > 0, word.count >= 2 else { continue }
                if let fieldFrame, !fieldFrame.insetBy(dx: -2, dy: -2).contains(rect) {
                    continue
                }
                checked += 1
                let local = rect.offsetBy(dx: -windowFrame.minX, dy: -windowFrame.minY)
                let padded = CGRect(x: local.minX * scale - 4, y: local.minY * scale - 3,
                                    width: local.width * scale + 8, height: local.height * scale + 6)
                let canvas = CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
                let pixel = padded.intersection(canvas)
                guard !pixel.isEmpty, let crop = image.cropping(to: pixel.integral) else {
                    misses.append("\(word)→offscreen"); continue
                }
                let read = ocrWord(crop)
                let clean = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
                if clean(read) == clean(word) || clean(read).contains(clean(word)) {
                    matched += 1
                } else {
                    misses.append("\(word)→\(read.isEmpty ? "∅" : read)")
                }
            }
            print("geometry check: \(matched)/\(checked) word rects read back as their word"
                + (misses.isEmpty ? "" : showsContents || current.contains("Lodestar probe")
                    ? " · misses: \(misses.prefix(6).joined(separator: ", "))" : " · \(misses.count) misses"))
            if let imagePath, ["Brave Browser", "TextEdit"].contains(name) {
                annotate(image, rects: rects, windowFrame: windowFrame, scale: scale, path: imagePath)
            }
        }
    }

    let runsBefore = fontRuns(field, length: ns.length)
    if let runsBefore {
        let fonts = Set(runsBefore.map(\.1))
        print("attributed text: \(runsBefore.count) runs · fonts \(fonts.sorted().joined(separator: ", "))")
    } else {
        print("attributed text: unsupported")
    }

    let parts = fix.split(separator: "=").map(String.init)
    if write || inPlace, parts.count == 2, case let target = ns.range(of: parts[0]), target.location != NSNotFound {
        let beforeSelection = selectedRange(field)
        var selectError = AXError.success, replaceError = AXError.success
        let selectMs = milliseconds { selectError = select(field, target) }
        let selectedNow = AX.string(field, kAXSelectedTextAttribute as String) ?? ""
        let replaceMs = milliseconds {
            replaceError = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, parts[1] as CFString)
        }
        usleep(useconds_t(settleMs * 1000))
        var after = AX.string(field, kAXValueAttribute as String) ?? ""
        let expected = ns.replacingCharacters(in: target, with: parts[1])
        if after != expected, typeFix {
            let previous = NSWorkspace.shared.frontmostApplication
            bringForward(running)
            usleep(400_000)
            AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            usleep(200_000)
            select(field, target)
            usleep(100_000)
            if holdsFocus(field, pid: running.processIdentifier) {
                let ms = milliseconds { typeText(parts[1], to: running.processIdentifier) }
                usleep(300_000)
                after = AX.string(field, kAXValueAttribute as String) ?? ""
                print(String(format: "select + typed keystrokes: %.1f ms · text %@", ms,
                             after == expected ? "EXACT" : "DIFFERS: \(shown(after))"))
                if restoreCaret {
                    let end = (after as NSString).length
                    let caretBefore = selectedRange(field)
                    select(field, NSRange(location: end, length: 0))
                    usleep(150_000)
                    let caretNow = selectedRange(field)
                    typeText("Z", to: running.processIdentifier)
                    usleep(250_000)
                    let continued = (AX.string(field, kAXValueAttribute as String) ?? "").hasSuffix("Z")
                    postKey(51, flags: [], to: running.processIdentifier)
                    usleep(150_000)
                    print("caret after fix \(caretBefore.map { "\($0.location)" } ?? "?") → restored to \(caretNow.map { "\($0.location)" } ?? "?") of \(end) · next keystroke lands at the end: \(continued ? "yes" : "NO")")
                }
                if undo {
                    postKey(6, flags: .maskCommand, to: running.processIdentifier)
                    usleep(500_000)
                    let undone = AX.string(field, kAXValueAttribute as String) ?? ""
                    print("⌘Z after typed fix: " + (undone == current ? "REVERTS exactly" : undone == after ? "no change" : "changed to \(shown(undone))"))
                    after = undone
                }
            } else {
                print("typed fix skipped: the probe field did not hold focus")
            }
            bringForward(previous)
            usleep(300_000)
        }
        if after != expected, !typeFix {
            var ok = false
            let ms = milliseconds { ok = replaceRange(field, target, with: parts[1]) }
            usleep(200_000)
            after = AX.string(field, kAXValueAttribute as String) ?? ""
            print(String(format: "AXSelectedText ignored → AXReplaceRangeWithText: %@ (%.1f ms) · text %@",
                         ok ? "accepted" : "refused", ms, after == expected ? "EXACT" : "still differs"))
        }
        let clean = after == expected
        print(String(format: "fix '%@'→'%@': select %@ (%.1f ms, selected '%@') · replace %@ (%.1f ms) · text %@",
                     parts[0], parts[1], selectError == .success ? "ok" : "AXError \(selectError.rawValue)", selectMs,
                     selectedNow, replaceError == .success ? "ok" : "AXError \(replaceError.rawValue)", replaceMs,
                     clean ? "EXACT" : "DIFFERS: \(shown(after))"))
        if let runsBefore, let runsAfter = fontRuns(field, length: (after as NSString).length) {
            let names = (before: fontName(at: ns.range(of: "Ghostty").location, in: runsBefore),
                         after: fontName(at: (after as NSString).range(of: "Ghostty").location, in: runsAfter))
            print("formatting: 'Ghostty' font \(names.before) → \(names.after)"
                + " · runs \(runsBefore.count) → \(runsAfter.count)")
        }
        if let caret = selectedRange(field) {
            print("caret after fix: \(caret.location)+\(caret.length) (was \(beforeSelection.map { "\($0.location)+\($0.length)" } ?? "?"))")
        }

        if undo, !typeFix {
            let previous = NSWorkspace.shared.frontmostApplication
            bringForward(running)
            usleep(500_000)
            AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            usleep(200_000)
            guard holdsFocus(field, pid: running.processIdentifier) else {
                print("⌘Z test skipped: the probe field did not hold focus")
                bringForward(previous)
                return
            }
            postKey(6, flags: .maskCommand, to: running.processIdentifier)
            usleep(500_000)
            let undone = AX.string(field, kAXValueAttribute as String) ?? ""
            print("⌘Z in the app: " + (undone == current ? "REVERTS the fix exactly"
                    : undone == after ? "no change"
                    : "changed to \(shown(undone))"))
            bringForward(previous)
            usleep(300_000)
        }
    }

    if notify {
        listen(field: field, pid: running.processIdentifier)
    }

    if inPlace, !write, parts.count == 2 {
        let now = (AX.string(field, kAXValueAttribute as String) ?? "") as NSString
        let fixed = now.range(of: parts[1])
        if now as String != current, fixed.location != NSNotFound {
            select(field, fixed)
            AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, parts[0] as CFString)
        }
        var back = AX.string(field, kAXValueAttribute as String) ?? ""
        if back != current, typeFix, fixed.location != NSNotFound {
            let previous = NSWorkspace.shared.frontmostApplication
            bringForward(running)
            usleep(300_000)
            AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            usleep(150_000)
            select(field, fixed)
            usleep(100_000)
            if holdsFocus(field, pid: running.processIdentifier) {
                typeText(parts[0], to: running.processIdentifier)
            }
            usleep(300_000)
            back = AX.string(field, kAXValueAttribute as String) ?? ""
            bringForward(previous)
        }
        print("restore in place: \(back == current ? "exact" : "DIFFERS: \(shown(back))")")
    }

    if write, !hold {
        readMs = milliseconds { print("restore original: \(setText(original))") }
    }
}

private func editorUndo(_ args: inout [String]) {
    let bold = has("--bold", in: &args)
    let forceTyped = has("--typed", in: &args)
    let pause = useconds_t((value(of: "--pause", in: &args).flatMap(Int.init) ?? 1500) * 1000)
    guard let appName = args.first else { fail("usage: probe editor undo <app> [--bold] [--typed] [--pause ms]") }
    let (running, application) = app(named: appName)
    let pid = running.processIdentifier
    let name = running.localizedName ?? appName
    guard let field = AX.element(application, kAXFocusedUIElementAttribute as String) else {
        fail("\(name): no focused field — click into a blank one first")
    }
    let role = AX.string(field, kAXRoleAttribute as String) ?? "?"
    let subrole = AX.string(field, kAXSubroleAttribute as String) ?? "–"
    print("\(name) · \(role) \(subrole)")
    guard subrole != "AXSecureTextField" else { fail("\(name): a secure field — never written") }

    func read() -> String {
        AX.string(field, kAXValueAttribute as String) ?? ""
    }
    func plain(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let existing = plain(read())
    guard existing.isEmpty || existing.hasPrefix("Lodestar probe") else {
        fail("\(name): the focused field is not empty (\(shown(existing))) — open a blank one")
    }
    let typed = forceTyped || typesFixes(running)
    print("fixes written by \(typed ? "typing" : "AXSelectedText, typed only if the app ignores it")")

    let previous = NSWorkspace.shared.frontmostApplication
    bringForward(running)
    let forward = ContinuousClock.now + .seconds(3)
    while NSWorkspace.shared.frontmostApplication?.processIdentifier != pid, ContinuousClock.now < forward {
        CFRunLoopRunInMode(.defaultMode, 0.1, false)
    }
    usleep(300_000)
    AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    let focusBy = ContinuousClock.now + .seconds(2)
    while !holdsFocus(field, pid: pid), ContinuousClock.now < focusBy {
        usleep(100_000)
    }
    guard holdsFocus(field, pid: pid, explain: true) else {
        bringForward(previous)
        fail("\(name): the field did not take focus")
    }

    func clear() {
        postKey(0, flags: .maskCommand, to: pid)
        usleep(150_000)
        postKey(51, flags: [], to: pid)
        usleep(300_000)
    }
    defer {
        if holdsFocus(field, pid: pid) {
            clear()
        }
        print("field emptied: \(plain(read()).isEmpty ? "yes" : "NO — \(shown(read()))")")
        bringForward(previous)
    }

    func settles(to target: String, within seconds: Double) -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        repeat {
            if plain(read()) == plain(target) {
                return true
            }
            usleep(20000)
        } while ContinuousClock.now < deadline
        return false
    }

    let head = "Lodestar probe: Their going to recieve the files from "
    let tail = " tomorrow, its fine."
    func typeProbe() -> Bool {
        clear()
        typeText(head, to: pid)
        if bold {
            postKey(11, flags: .maskCommand, to: pid)
        }
        typeText("Ghostty", to: pid)
        if bold {
            postKey(11, flags: .maskCommand, to: pid)
        }
        typeText(tail, to: pid)
        usleep(pause)
        return plain(read()) == editorProbeText
    }

    let fixes = [("Their", "They're"), ("recieve", "receive"), ("its fine", "it's fine")]
    let probe = editorProbeText as NSString
    let targets = fixes.map { (range: probe.range(of: $0.0), original: $0.0, replacement: $0.1) }
    var expected = editorProbeText
    var states = [editorProbeText]
    for target in targets.reversed() {
        expected = (expected as NSString).replacingCharacters(in: target.range, with: target.replacement)
        states.append(expected)
    }
    let fixed = expected
    let boldAt = { (text: String) in (text as NSString).range(of: "Ghostty").location }

    func write(_ range: NSRange, _ text: String, giving target: String) -> String {
        let before = read()
        _ = select(field, range)
        if !typed {
            AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
            if settles(to: target, within: 0.3) {
                return "written"
            }
            guard read() == before else { return "FAILED: the write changed the text to \(shown(read()))" }
            _ = select(field, range)
        }
        typeText(text, to: pid)
        guard settles(to: target, within: 0.6) else { return "FAILED: typing gave \(shown(read()))" }
        return "typed"
    }

    func caretToEnd() {
        _ = select(field, NSRange(location: (read() as NSString).length, length: 0))
        usleep(50000)
    }

    func undoPresses(_ known: [String]) {
        guard holdsFocus(field, pid: pid, explain: true) else { print("  ⌘Z skipped: focus moved"); return }
        var still = 0
        var last = plain(read())
        for press in 1 ... 6 {
            postKey(6, flags: .maskCommand, to: pid)
            usleep(450_000)
            let now = plain(read())
            let said = if now == editorProbeText {
                "ALL FIXES BACK (the typing as it was)"
            } else if now.isEmpty {
                "FIELD EMPTY — went past the fixes into the typing"
            } else if now == last {
                "no change"
            } else if let index = known.firstIndex(of: now) {
                "\(index) of \(known.count - 1) fixes taken back"
            } else {
                "OTHER: \(shown(now))"
            }
            print("  ⌘Z \(press): \(said)")
            if now == editorProbeText || now.isEmpty {
                return
            }
            still = now == last ? still + 1 : 0
            if still >= 2 {
                return
            }
            last = now
        }
    }

    func fonts(_ label: String) {
        guard bold else { return }
        let text = read()
        let runs = fontRuns(field, length: (text as NSString).length)
        print("  font at 'Ghostty' \(label): \(fontName(at: boldAt(text), in: runs)) · \(runs?.count ?? 0) runs")
    }

    print("\n— one write per fix —")
    guard typeProbe() else { fail("\(name): the probe text did not type cleanly: \(shown(read()))") }
    fonts("before")
    for (index, target) in targets.reversed().enumerated() {
        let landed = write(target.range, target.replacement, giving: states[index + 1])
        caretToEnd()
        print("  '\(target.original)' → '\(target.replacement)': \(landed)")
    }
    print("  text: \(plain(read()) == fixed ? "all three fixed" : "DIFFERS: \(shown(read()))")")
    fonts("after")
    undoPresses(states.reversed())

    print("\n— one write for the batch —")
    guard typeProbe() else { fail("\(name): the probe text did not type cleanly the second time: \(shown(read()))") }
    let first = targets.map(\.range.location).min()!
    let end = targets.map { $0.range.location + $0.range.length }.max()!
    let stretch = NSRange(location: first, length: end - first)
    let replacement = (fixed as NSString).substring(with: NSRange(location: first, length: (fixed as NSString).length - (probe.length - end) - first))
    if let runs = fontRuns(field, length: (read() as NSString).length) {
        let inside = runs.filter { NSIntersectionRange($0.0, stretch).length > 0 }
        print("  the stretch holds \(inside.count) font run\(inside.count == 1 ? "" : "s"): \(Set(inside.map(\.1)).sorted().joined(separator: ", "))")
    } else {
        print("  the stretch's formatting: unreadable (no attributed string)")
    }
    fonts("before")
    print("  one write of \(stretch.length) → \((replacement as NSString).length) characters: \(write(stretch, replacement, giving: fixed))")
    caretToEnd()
    print("  text: \(plain(read()) == fixed ? "all three fixed" : "DIFFERS: \(shown(read()))")")
    fonts("after")
    undoPresses([fixed, editorProbeText])
}

private func typesFixes(_ running: NSRunningApplication) -> Bool {
    if running.bundleIdentifier?.lowercased() == "com.microsoft.outlook" {
        return true
    }
    guard let bundle = running.bundleURL else { return false }
    let frameworks = bundle.appendingPathComponent("Contents/Frameworks")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: frameworks.path)) ?? []
    if names.contains("Electron Framework.framework") {
        return true
    }
    for name in names where name.hasSuffix(" Framework.framework") {
        let versions = frameworks.appendingPathComponent(name).appendingPathComponent("Versions")
        for version in (try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? [] {
            let helpers = versions.appendingPathComponent(version).appendingPathComponent("Helpers")
            let apps = (try? FileManager.default.contentsOfDirectory(atPath: helpers.path)) ?? []
            if apps.contains(where: { $0.hasSuffix("Helper (Renderer).app") }) {
                return true
            }
        }
    }
    return false
}

private func listen(field: AXUIElement, pid: pid_t) {
    var observer: AXObserver?
    let callback: AXObserverCallback = { _, _, notification, refcon in
        guard let refcon else { return }
        let log = Unmanaged<NotificationLog>.fromOpaque(refcon).takeUnretainedValue()
        log.seen.append((notification as String, ContinuousClock.now))
    }
    guard AXObserverCreate(pid, callback, &observer) == .success, let observer else {
        print("notifications: could not create an observer")
        return
    }
    let log = NotificationLog()
    let refcon = Unmanaged.passUnretained(log).toOpaque()
    let application = AXUIElementCreateApplication(pid)
    var registered: [String] = []
    for name in [kAXValueChangedNotification, kAXSelectedTextChangedNotification] {
        if AXObserverAddNotification(observer, field, name as CFString, refcon) == .success {
            registered.append("field:\(name)")
        }
        if AXObserverAddNotification(observer, application, name as CFString, refcon) == .success {
            registered.append("app:\(name)")
        }
    }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
    func pump(_ seconds: Double) {
        CFRunLoopRunInMode(.defaultMode, seconds, false)
    }

    let length = AX.int(field, kAXNumberOfCharactersAttribute as String) ?? 0
    select(field, NSRange(location: length, length: 0))
    log.seen.removeAll()
    var start = ContinuousClock.now
    AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, " ok" as CFString)
    pump(0.6)
    let programmatic = log.seen.map { "\($0.0.replacingOccurrences(of: "AX", with: "")) +\(Int(start.duration(to: $0.1).inSeconds * 1000))ms" }

    AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    usleep(150_000)
    guard holdsFocus(field, pid: pid) else {
        print("notifications registered: \(registered.joined(separator: ", "))")
        print("  on a programmatic edit: \(programmatic.isEmpty ? "NONE" : programmatic.joined(separator: ", "))")
        print("  keystroke test skipped: the probe field is not the focused element of the frontmost app")
        return
    }
    log.seen.removeAll()
    start = ContinuousClock.now
    postKey(7, flags: [], to: pid)
    pump(0.6)
    let typed = log.seen.map { "\($0.0.replacingOccurrences(of: "AX", with: "")) +\(Int(start.duration(to: $0.1).inSeconds * 1000))ms" }
    postKey(51, flags: [], to: pid)
    pump(0.3)
    let value = AX.string(field, kAXValueAttribute as String) ?? ""
    print("notifications registered: \(registered.isEmpty ? "none" : registered.joined(separator: ", "))")
    print("  on a programmatic edit: \(programmatic.isEmpty ? "NONE" : programmatic.joined(separator: ", "))")
    print("  on a keystroke:         \(typed.isEmpty ? "NONE" : typed.joined(separator: ", "))"
        + (value.hasSuffix("x") ? " (the keystroke landed; delete did not)" : ""))
}

private func holdsFocus(_ field: AXUIElement, pid: pid_t, explain: Bool = false) -> Bool {
    let application = AXUIElementCreateApplication(pid)
    let front = NSWorkspace.shared.frontmostApplication
    guard front?.processIdentifier == pid else {
        if explain {
            print("  focus check: frontmost is \(front?.localizedName ?? "nothing"), not the probe's app")
        }
        return false
    }
    guard let focused = AX.element(application, kAXFocusedUIElementAttribute as String) else {
        if explain {
            print("  focus check: the app reports no focused element")
        }
        return false
    }
    var node: AXUIElement? = focused
    for _ in 0 ..< 8 {
        guard let current = node else { break }
        if CFEqual(current, field) {
            return true
        }
        node = AX.element(current, kAXParentAttribute as String)
    }
    if explain {
        print("  focus check: focused is \(AX.string(focused, kAXRoleAttribute as String) ?? "?") "
            + "\((AX.string(focused, "AXPlaceholderValue") ?? AX.string(focused, kAXDescriptionAttribute as String) ?? "").prefix(40).debugDescription), outside the probe field")
    }
    return false
}

private func typeKeys(_ text: String, to pid: pid_t) {
    guard !text.contains(where: \.isNewline) else { return }
    let words = text.components(separatedBy: " ")
    for (index, word) in words.enumerated() {
        if !word.isEmpty {
            typeText(word, to: pid)
        }
        if index < words.count - 1 {
            postKey(49, flags: [], to: pid)
        }
        usleep(60000)
    }
}

private func typeText(_ text: String, to pid: pid_t) {
    guard !text.contains(where: \.isNewline) else {
        print("typing refused: the text holds a line break, which a chat app would send")
        return
    }
    let units = Array(text.utf16)
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        event.postToPid(pid)
        usleep(20000)
    }
}

private func bringForward(_ app: NSRunningApplication?) {
    guard let id = app?.bundleIdentifier else { return }
    let command = Command("/usr/bin/osascript", ["-e", "tell application id \"\(id)\" to activate"],
                          environment: Programs.environment, output: .discard, errors: .inherit)
    switch Programs.runBlocking(command, timeout: .seconds(10)) {
    case let .failure(error):
        FileHandle.standardError.write(Data("probe: could not bring \(id) forward: \(error)\n".utf8))
    case let .success(result) where result.timedOut:
        FileHandle.standardError.write(Data("probe: bringing \(id) forward did not finish in 10 s\n".utf8))
    case .success:
        break
    }
}

private func postKey(_ code: CGKeyCode, flags: CGEventFlags, to pid: pid_t) {
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
        event.flags = flags
        event.postToPid(pid)
        usleep(20000)
    }
}

private func ocrWord(_ crop: CGImage) -> String {
    let width = crop.width * 3, height = crop.height * 3
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return "" }
    context.interpolationQuality = .high
    context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let scaled = context.makeImage() else { return "" }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    do {
        try VNImageRequestHandler(cgImage: scaled, options: [:]).perform([request])
    } catch {
        FileHandle.standardError.write(Data("probe: text recognition failed: \(error)\n".utf8))
    }
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
}

private func annotate(_ image: CGImage, rects: [CGRect?], windowFrame: CGRect, scale: CGFloat, path: String) {
    guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    context.setStrokeColor(CGColor(red: 1, green: 0.31, blue: 0, alpha: 1))
    context.setLineWidth(2 * scale / 2)
    for rect in rects.compactMap(\.self) where rect.width > 0 {
        let local = rect.offsetBy(dx: -windowFrame.minX, dy: -windowFrame.minY)
        let y = CGFloat(image.height) - local.maxY * scale
        context.stroke(CGRect(x: local.minX * scale, y: y, width: local.width * scale, height: local.height * scale))
    }
    guard let annotated = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                            "public.png" as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(destination, annotated, nil)
    CGImageDestinationFinalize(destination)
    print("annotated capture: \(path)")
}

private func editorResidency(_ args: inout [String]) {
    let idles = (value(of: "--idle", in: &args) ?? "1,2,5,10").split(separator: ",").compactMap { Double($0) }
    let prose: Set = ["slack", "messages", "microsoft outlook", "proton mail", "telegram", "claude",
                      "brave browser", "asana", "notes", "mail", "textedit", "signal", "discord"]
    let writing: Set<Keys.Kind> = [.letter, .digit, .space, .punctuation, .backspace]
    guard let vault = try? Vault.system() else { fail("the keychain is not available to this process") }
    let focus = EventLog(ring: vault.ring(.logbook)).readAll().filter { $0.kind == .focus && $0.app != nil }.sorted { $0.t < $1.t }
    guard !focus.isEmpty else { fail("no focus events") }
    let times = focus.map(\.t.timeIntervalSince1970)
    func app(at t: Double) -> String? {
        var lo = 0, hi = times.count - 1
        guard t >= times[0] else { return nil }
        while lo < hi {
            let mid = (lo + hi + 1) / 2; if times[mid] <= t {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return focus[lo].app
    }
    let directory = Paths.data.appendingPathComponent("keys", isDirectory: true)
    var totals = Array(repeating: (hours: 0.0, loads: 0), count: idles.count)
    var totalSpan = 0.0, totalDays = 0
    print("day          presses  prose   span h   " + idles.map { String(format: "%4.0f min: loaded h (%%) loads", $0) }.joined(separator: "   "))
    for day in KeyStore.days(in: directory) {
        let presses = KeyStore.presses(day: day, in: directory, ring: vault.ring(.health))
        guard let first = presses.first?.down, let last = presses.last?.down, presses.count > 500 else { continue }
        let span = last.timeIntervalSince(first) / 3600
        let proseTimes = presses.filter { writing.contains($0.kind) && !$0.chord }
            .map(\.down.timeIntervalSince1970)
            .filter { app(at: $0).map(prose.contains) ?? false }
        var line = String(format: "%@  %7d %6d  %6.1f   ", day, presses.count, proseTimes.count, span)
        for (index, idle) in idles.enumerated() {
            var loaded = 0.0, loads = 0, start: Double?, previous = 0.0
            for t in proseTimes {
                if let s = start, t - previous <= idle * 60 {
                    _ = s
                } else {
                    if let s = start {
                        loaded += previous + idle * 60 - s
                    }
                    start = t; loads += 1
                }
                previous = t
            }
            if let s = start {
                loaded += previous + idle * 60 - s
            }
            let hours = loaded / 3600
            totals[index].hours += hours; totals[index].loads += loads
            line += String(format: "%10.1f (%3.0f%%) %5d      ", hours, span > 0 ? 100 * hours / span : 0, loads)
        }
        totalSpan += span; totalDays += 1
        print(line)
    }
    guard totalDays > 0 else { return }
    print(String(format: "per day (%d days, active span %.1f h):", totalDays, totalSpan / Double(totalDays)))
    for (index, idle) in idles.enumerated() {
        print(String(format: "  unload after %2.0f min idle: loaded %.1f h a day (%.0f%% of the active day), %.0f loads a day",
                     idle, totals[index].hours / Double(totalDays), 100 * totals[index].hours / totalSpan,
                     Double(totals[index].loads) / Double(totalDays)))
    }
}

private func editorBench(_ args: inout [String]) {
    guard let path = args.first, let data = FileManager.default.contents(atPath: path),
          let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else {
        fail("usage: probe editor bench <model-output.json>")
    }
    func norm(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).map { String($0).lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" } }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
    var right = 0, wrong = 0, injected = 0, cleanMarks = 0, cleanRows = 0
    var fixedWhole = 0
    for row in rows {
        guard let text = row["text"] as? String, let want = (row["want"] ?? row["fixed"]) as? String,
              let got = row["got"] as? String else { continue }
        let session = EditorSession()
        session.record(sentence: text, corrected: got)
        var issues = session.issues(text: text, caret: nil)
        if ProcessInfo.processInfo.environment["FORM_ONLY"] != nil {
            let kept = issues.filter { $0.kind == .spelling || $0.note != nil
                || isFormCorrection($0.original, $0.replacement, language: "en_US")
            }
            if ProcessInfo.processInfo.environment["SHOW_DROPPED"] != nil, text != want {
                for issue in issues where !kept.contains(issue) {
                    let alone = (text as NSString).replacingCharacters(in: issue.range, with: issue.replacement)
                    if norm(alone) == norm(want) {
                        print("  dropped a right fix: \(issue.original) → \(issue.replacement)")
                    }
                }
            }
            issues = kept
        }
        if text == want {
            cleanRows += 1; cleanMarks += issues.count; wrong += issues.count
            if has("--show-notes", in: &args) || ProcessInfo.processInfo.environment["SHOW_NOTES"] != nil {
                for issue in issues where issue.note != nil || ProcessInfo.processInfo.environment["SHOW_ALL"] != nil {
                    let ns = text as NSString
                    let from = max(0, issue.range.location - 30)
                    let context = ns.substring(with: NSRange(location: from, length: min(ns.length - from, issue.range.length + 45)))
                    print("  [\(issue.note ?? "\(issue.original) → \(issue.replacement)")] …\(context)…")
                }
            }
            continue
        }
        injected += 1
        var applied = text as NSString
        for issue in issues.sorted(by: { $0.range.location > $1.range.location }) {
            let alone = (text as NSString).replacingCharacters(in: issue.range, with: issue.replacement)
            if norm(alone) == norm(want) {
                right += 1
            } else {
                wrong += 1
            }
            applied = applied.replacingCharacters(in: issue.range, with: issue.replacement) as NSString
        }
        if norm(applied as String) == norm(want) {
            fixedWhole += 1
        }
    }
    let marks = right + wrong
    print(String(format: "%@: marks right %d/%d (%.0f%%) · errors caught %d/%d (%.0f%%) · false marks per clean sentence %.2f · whole sentence fixed %d",
                 (path as NSString).lastPathComponent, right, marks, 100 * Double(right) / Double(max(1, marks)),
                 right, injected, 100 * Double(right) / Double(max(1, injected)),
                 Double(cleanMarks) / Double(max(1, cleanRows)), fixedWhole))
}

func isFormCorrection(_ original: String, _ replacement: String, language: String) -> Bool {
    let a = original.split(whereSeparator: \.isWhitespace).map { EditorTextNormalize($0) }
    let b = replacement.split(whereSeparator: \.isWhitespace).map { EditorTextNormalize($0) }
    let setA = Set(a), setB = Set(b)
    let added = setB.subtracting(setA), removed = setA.subtracting(setB)
    let little: Set = ["a", "an", "the", "to", "of", "in", "on", "at", "for", "and", "is", "was", "it", "that"]
    if added.isEmpty, removed.isEmpty {
        return true
    }
    if removed.isEmpty, added.isSubset(of: little) {
        return true
    }
    if added.isEmpty, removed.isSubset(of: little) {
        return true
    }
    guard removed.count == 1, added.count == 1, let from = removed.first, let to = added.first else { return true }
    if EditorSpelling.isMisspelled(from, language: language) {
        return true
    }
    let confusables: [Set<String>] = [
        ["their", "there", "they're"], ["its", "it's"], ["your", "you're"], ["then", "than"],
        ["affect", "effect"], ["lose", "loose"], ["whose", "who's"], ["to", "too", "two"],
        ["fewer", "less"], ["lie", "lay"], ["were", "we're", "where"], ["accept", "except"],
        ["a", "an"], ["of", "have"], ["could", "couldn't"], ["i", "me"], ["he", "him"], ["she", "her"],
        ["we", "us"], ["they", "them"], ["who", "whom"], ["that", "which"],
        ["is", "are", "was", "were", "be", "been", "am", "being"], ["has", "have", "had"],
        ["does", "do", "did", "done"], ["doesn't", "don't", "didn't"], ["isn't", "aren't", "wasn't", "weren't"],
        ["this", "these"], ["that", "those"],
    ]
    if confusables.contains(where: { $0.contains(from) && $0.contains(to) }) {
        return true
    }
    if ProcessInfo.processInfo.environment["FORM_TYPO"] != nil, typoDistance(from, to) <= 2 {
        return true
    }
    return lemma(from) == lemma(to)
}

private func typoDistance(_ a: String, _ b: String) -> Int {
    let x = Array(a), y = Array(b)
    var d = Array(repeating: Array(repeating: 0, count: y.count + 1), count: x.count + 1)
    for i in 0 ... x.count {
        d[i][0] = i
    }
    for j in 0 ... y.count {
        d[0][j] = j
    }
    if x.isEmpty || y.isEmpty {
        return max(x.count, y.count)
    }
    for i in 1 ... x.count {
        for j in 1 ... y.count {
            d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] {
                d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
            }
        }
    }
    return d[x.count][y.count]
}

private func EditorTextNormalize(_ s: Substring) -> String {
    String(s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").filter { $0.isLetter || $0 == "'" })
}

private func lemma(_ word: String) -> String {
    let tagger = NLTagger(tagSchemes: [.lemma])
    tagger.string = word
    let (tag, _) = tagger.tag(at: word.startIndex, unit: .word, scheme: .lemma)
    return tag?.rawValue.lowercased() ?? word
}

func editorCost(_ args: inout [String]) {
    let rounds = Int(args.first ?? "") ?? 10
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
    func timed<T>(_ body: () -> T) -> (T, Double) {
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let value = body()
        return (value, Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6)
    }
    func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }
    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        guard var element = copy(appElement, kAXFocusedUIElementAttribute).map({ $0 as! AXUIElement }) else { continue }
        if let ancestor = copy(element, "AXEditableAncestor") {
            element = ancestor as! AXUIElement
        }
        guard let role = copy(element, kAXRoleAttribute) as? String, editableRoles.contains(role),
              let text = copy(element, kAXValueAttribute) as? String else { continue }
        var perCall: [String: [Double]] = [:]
        var perRead: [Double] = []
        for _ in 0 ..< rounds {
            var total = 0.0
            func step(_ name: String, _ body: () -> Void) {
                let (_, ms) = timed(body)
                perCall[name, default: []].append(ms)
                total += ms
            }
            var focused = element
            step("focused element") { _ = copy(appElement, kAXFocusedUIElementAttribute) }
            step("editable ancestor") {
                if let a = copy(element, "AXEditableAncestor") {
                    focused = a as! AXUIElement
                }
            }
            step("role") { _ = copy(focused, kAXRoleAttribute) }
            step("subrole") { _ = copy(focused, kAXSubroleAttribute) }
            step("value settable") { _ = settable(focused, kAXValueAttribute) }
            step("range settable") { _ = settable(focused, kAXSelectedTextRangeAttribute) }
            step("value (the text)") { _ = copy(focused, kAXValueAttribute) }
            step("selected range") { _ = copy(focused, kAXSelectedTextRangeAttribute) }
            step("position") { _ = copy(focused, kAXPositionAttribute) }
            step("size") { _ = copy(focused, kAXSizeAttribute) }
            var window: AXUIElement?
            step("window") { window = copy(focused, kAXWindowAttribute).map { $0 as! AXUIElement } }
            step("window frame") {
                if let window {
                    _ = copy(window, kAXPositionAttribute); _ = copy(window, kAXSizeAttribute)
                }
            }
            perRead.append(total)
        }
        perRead.sort()
        let name = app.localizedName ?? "pid \(app.processIdentifier)"
        print(String(format: "%@ · %@ · %d chars · one read: p50 %.1f ms, max %.1f ms", name, role,
                     (text as NSString).length, perRead[perRead.count / 2], perRead.last ?? 0))
        for (call, v) in perCall.sorted(by: { $0.value.reduce(0, +) > $1.value.reduce(0, +) }).prefix(4) {
            let s = v.sorted()
            print(String(format: "    %-18@ p50 %.2f ms  max %.2f ms", call as NSString, s[s.count / 2], s.last ?? 0))
        }
    }
}
