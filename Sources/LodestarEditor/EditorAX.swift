import AppKit
import LodestarCore
import LodestarShell
import LodestarWindows
import Synchronization

package struct EditorField {
    let element: AXUIElement
    let pid: pid_t
    let appName: String
    let bundleID: String?
    var text: String
    var caret: Int?
    var frame: CGRect?
    var windowFrame: CGRect?

    func isSame(as other: EditorField) -> Bool {
        pid == other.pid && CFEqual(element, other.element)
    }
}

package protocol EditorFieldSource {
    func focusedField(frontmost: pid_t?) -> EditorField?
    func rects(for ranges: [NSRange], in field: EditorField) -> [CGRect?]
    func replace(_ range: NSRange, expected: String, with text: String, in field: EditorField) -> Bool
}

package struct AXFieldSource: EditorFieldSource {
    package func focusedField(frontmost: pid_t?) -> EditorField? {
        EditorAX.focusedField(frontmost: frontmost)
    }

    package func rects(for ranges: [NSRange], in field: EditorField) -> [CGRect?] {
        EditorAX.rects(for: ranges, in: field)
    }

    package func replace(_ range: NSRange, expected: String, with text: String, in field: EditorField) -> Bool {
        EditorAX.replace(range, expected: expected, with: text, in: field, post: { Self.type($0, to: field.pid) })
    }

    package static func type(_ text: String, to pid: pid_t, pace: useconds_t = 15000) {
        let units = Array(text.utf16)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.flags = event.flags.withoutModifiers
            event.setIntegerValueField(.eventSourceUserData, value: SystemEvents.ownMark)
            SystemEvents.post(event, toPid: pid)
            if pace > 0 {
                usleep(pace)
            }
        }
    }

    package static func strike(_ code: CGKeyCode, to pid: pid_t, pace: useconds_t = 15000,
                               flags: CGEventFlags = [])
    {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: SystemEvents.ownMark)
            SystemEvents.post(event, toPid: pid)
            if pace > 0 {
                usleep(pace)
            }
        }
    }
}

package enum EditorAX {
    package static let queue = DispatchQueue(label: "com.vaccone.lodestar.editor.ax", qos: .userInitiated)
    static let timeout: Float = 0.25
    private static let systemWide = AX.systemWide()

    static func focusedField(frontmost: pid_t? = nil) -> EditorField? {
        dispatchPrecondition(condition: .onQueue(queue))
        // System-wide AXFocusedUIElement can fail (-25204), so the frontmost app is asked instead.
        guard var element = AX.element(systemWide, kAXFocusedUIElementAttribute as String)
            ?? frontmost.flatMap({ pid -> AXUIElement? in
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, timeout)
                return AX.element(app, kAXFocusedUIElementAttribute as String)
            })
        else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid != getpid() else { return nil }
        let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        guard !EditorFieldGate.refusesApp(bundleID) else { return nil }
        AXUIElementSetMessagingTimeout(element, timeout)
        // Rich web editors focus a node inside the field; AXEditableAncestor names the field itself.
        if let ancestor = AX.element(element, "AXEditableAncestor") {
            element = ancestor
            AXUIElementSetMessagingTimeout(element, timeout)
        }
        var facts = EditorFieldFacts(role: AX.string(element, kAXRoleAttribute as String) ?? "",
                                     subrole: AX.string(element, kAXSubroleAttribute as String) ?? "",
                                     bundleID: bundleID,
                                     valueSettable: settable(element, kAXValueAttribute as String),
                                     rangeSettable: settable(element, kAXSelectedTextRangeAttribute as String))
        if facts.isSingleLine {
            facts.roleDescription = AX.string(element, kAXRoleDescriptionAttribute as String) ?? ""
            facts.description = AX.string(element, kAXDescriptionAttribute as String) ?? ""
            facts.title = AX.string(element, kAXTitleAttribute as String) ?? ""
            facts.placeholder = AX.string(element, "AXPlaceholderValue") ?? ""
            if facts.asksWhereItStands {
                facts.insideWebArea = isInsideWebArea(element)
            }
        }
        guard EditorFieldGate.verdict(facts) == .read, let text = AX.string(element, kAXValueAttribute as String) else { return nil }
        let app = NSRunningApplication(processIdentifier: pid)
        var field = EditorField(element: element, pid: pid, appName: app?.localizedName ?? "",
                                bundleID: bundleID, text: text)
        if let selection = selectedRange(element), selection.length == 0 {
            field.caret = selection.location
        }
        field.frame = frame(of: element)
        if let window = AX.element(element, kAXWindowAttribute as String) {
            field.windowFrame = frame(of: window)
        }
        return field
    }

    static func isReadable(role: String, subrole: String, valueSettable: Bool, rangeSettable: Bool) -> Bool {
        EditorFieldGate.verdict(EditorFieldFacts(role: role, subrole: subrole, valueSettable: valueSettable,
                                                 rangeSettable: rangeSettable)) == .read
    }

    static func isInsideWebArea(_ element: AXUIElement) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        return placeMemory.answer(for: element) { walkUpToWebArea(element) }
    }

    // stoic:allow(nonisolated-unsafe): read and written only by `isInsideWebArea`, whose first line is `dispatchPrecondition(condition: .onQueue(queue))`, so every access is on the editor's one serial AX queue
    nonisolated(unsafe) static var placeMemory = PlaceMemory()

    static func walkUpToWebArea(_ element: AXUIElement) -> Bool? {
        var node = element
        for _ in 0 ..< 40 {
            guard let parent = AX.element(node, kAXParentAttribute as String) else { return nil }
            let role = AX.string(parent, kAXRoleAttribute as String)
            if role == "AXWebArea" {
                return true
            }
            if role == kAXWindowRole as String {
                return false
            }
            node = parent
        }
        return nil
    }

    static func stillReads(_ text: String, range: NSRange, expected: String) -> Bool {
        let ns = text as NSString
        return range.location >= 0 && range.location + range.length <= ns.length
            && ns.substring(with: range) == expected
    }

    static func restoredCaret(before: NSRange, fixed range: NSRange, replacementLength: Int) -> NSRange {
        let delta = replacementLength - range.length
        let location = before.location >= range.location + range.length ? before.location + delta : before.location
        return NSRange(location: max(0, location), length: before.length)
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let p = AX.point(element, kAXPositionAttribute as String),
              let s = AX.size(element, kAXSizeAttribute as String) else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func settable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var flag: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &flag) == .success && flag.boolValue
    }

    static func selectedRange(_ element: AXUIElement) -> NSRange? {
        guard let raw = AX.copy(element, kAXSelectedTextRangeAttribute as String),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    @discardableResult
    static func select(_ element: AXUIElement, _ range: NSRange) -> Bool {
        var cf = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &cf) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    static func wake(_ pid: pid_t) {
        AXWarmer.warm(pid)
    }

    static func isChromiumBrowser(_ bundle: URL) -> Bool {
        AXWarmer.isChromiumBrowser(bundle)
    }

    private static func bounds(_ element: AXUIElement, _ range: NSRange) -> CGRect? {
        var cf = CFRange(location: range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &cf) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
                  element, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &out,
              ) == .success,
              let raw = out, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(raw as! AXValue, .cgRect, &rect), rect.width > 0, rect.height > 0 else { return nil }
        return rect
    }

    /// Some web apps answer every range's bounds with its whole line; then the text nodes inside are measured.
    static func rects(for ranges: [NSRange], in field: EditorField) -> [CGRect?] {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !ranges.isEmpty else { return [] }
        var direct = ranges.map { bounds(field.element, $0) }
        let wholeLine = zip(ranges, direct).contains { range, rect in
            guard let rect, range.length > 1, let first = bounds(field.element, NSRange(location: range.location, length: 1))
            else { return false }
            return first == rect
        }
        if wholeLine || direct.allSatisfy({ $0 == nil }), let byNode = nodeRects(for: ranges, in: field) {
            direct = byNode
        }
        return direct.map { rect in
            guard let rect else { return nil }
            if let frame = field.frame, !frame.insetBy(dx: -Grid.hair, dy: -Grid.hair).contains(rect) {
                return nil
            }
            if let window = field.windowFrame, !window.intersects(rect) {
                return nil
            }
            return rect
        }
    }

    private static func nodeRects(for ranges: [NSRange], in field: EditorField) -> [CGRect?]? {
        var nodes: [(AXUIElement, NSString)] = []
        var budget = 600
        func walk(_ element: AXUIElement, depth: Int) {
            guard depth < 24, budget > 0 else { return }
            budget -= 1
            if AX.string(element, kAXRoleAttribute as String) == "AXStaticText",
               let value = AX.string(element, kAXValueAttribute as String), !value.isEmpty
            {
                nodes.append((element, value as NSString))
            }
            for child in AX.elements(element, kAXChildrenAttribute as String) ?? [] {
                walk(child, depth: depth + 1)
            }
        }
        walk(field.element, depth: 0)
        guard !nodes.isEmpty else { return nil }
        let text = field.text as NSString
        var placed: [(AXUIElement, NSRange)] = []
        var from = 0
        for (node, value) in nodes {
            let found = text.range(of: value as String, range: NSRange(location: from, length: text.length - from))
            guard found.location != NSNotFound else { continue }
            placed.append((node, found))
            from = found.location + found.length
        }
        return ranges.map { range in
            guard let (node, span) = placed.first(where: { NSLocationInRange(range.location, $0.1) }),
                  range.location + range.length <= span.location + span.length else { return nil }
            return bounds(node, NSRange(location: range.location - span.location, length: range.length))
        }
    }

    /// Chromium, Electron and Outlook ignore AX writes to selected text; select the range and type instead.
    static func replace(_ range: NSRange, expected: String, with text: String, in field: EditorField,
                        post: (String) -> Void) -> Bool
    {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let current = AX.string(field.element, kAXValueAttribute as String),
              stillReads(current, range: range, expected: expected) else { return false }
        let ns = current as NSString
        let before = selectedRange(field.element)
        let target = ns.replacingCharacters(in: range, with: text)
        guard select(field.element, range) else { return false }
        if fixesByTyping(bundleID: field.bundleID, pid: field.pid) {
            post(text)
            guard settles(field.element, to: target, within: 0.6) else { return false }
        } else {
            _ = AXUIElementSetAttributeValue(field.element, kAXSelectedTextAttribute as CFString, text as CFString)
            if !settles(field.element, to: target, within: 0.3) {
                if AX.string(field.element, kAXValueAttribute as String) == current {
                    select(field.element, range)
                    post(text)
                    guard settles(field.element, to: target, within: 0.6) else { return false }
                } else if AX.string(field.element, kAXValueAttribute as String) != target {
                    return false
                }
            }
        }
        if let before {
            settleCaret(field.element, at: restoredCaret(before: before, fixed: range,
                                                         replacementLength: (text as NSString).length))
        }
        return true
    }

    package static func fixesByTyping(bundleID: String?, chromium: Bool, electron: Bool) -> Bool {
        chromium || electron || bundleID?.lowercased() == "com.microsoft.outlook"
    }

    private static let typed = Mutex<[String: Bool]>([:])

    package static func fixesByTyping(bundleID: String?, pid: pid_t) -> Bool {
        guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL else {
            return fixesByTyping(bundleID: bundleID, chromium: false, electron: false)
        }
        if let known = typed.withLock({ $0[bundle.path] }) {
            return known
        }
        let electron = FileManager.default.fileExists(
            atPath: bundle.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path,
        )
        let answer = fixesByTyping(bundleID: bundleID, chromium: AXWarmer.isChromiumBrowser(bundle), electron: electron)
        typed.withLock { $0[bundle.path] = answer }
        return answer
    }

    /// Chromium applies typed text late and moves the caret after a restore, so the caret is re-asserted briefly.
    private static func settleCaret(_ element: AXUIElement, at wanted: NSRange) {
        select(element, wanted)
        let deadline = ContinuousClock.now + .seconds(0.25)
        var steady = 0
        while ContinuousClock.now < deadline, steady < 3 {
            usleep(30000)
            if selectedRange(element) == wanted {
                steady += 1
            } else {
                steady = 0
                select(element, wanted)
            }
        }
    }

    /// Some apps apply an accessibility write up to a quarter second late.
    private static func settles(_ element: AXUIElement, to target: String, within seconds: Double) -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        repeat {
            if AX.string(element, kAXValueAttribute as String) == target {
                return true
            }
            usleep(30000)
        } while ContinuousClock.now < deadline
        return AX.string(element, kAXValueAttribute as String) == target
    }
}

struct EditorFieldFacts {
    var role = ""
    var subrole = ""
    var roleDescription = ""
    var description = ""
    var title = ""
    var placeholder = ""
    var bundleID: String?
    var valueSettable = false
    var rangeSettable = false
    var insideWebArea = false

    var isSingleLine: Bool {
        role == "AXTextField" || role == "AXComboBox"
    }

    var isBrowser: Bool {
        AppCategory.of(bundleID: bundleID, declared: nil).kind == "browser"
    }

    var asksWhereItStands: Bool {
        role == "AXTextField" && isBrowser
    }
}

enum EditorFieldGate {
    enum Reason: Equatable {
        case notText, secure, launcher, search, comboBox, addressBar, notEditable
    }

    enum Verdict: Equatable {
        case read
        case refused(Reason)
    }

    static let launchers: Set<String> = [
        "com.raycast.macos", "com.runningwithcrayons.alfred", "com.apple.spotlight", "at.obdev.launchbar",
    ]

    static func refusesApp(_ bundleID: String?) -> Bool {
        bundleID.map { launchers.contains($0.lowercased()) } ?? false
    }

    private static let editableRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox"]

    static func namesSearch(_ names: [String]) -> Bool {
        names.contains { $0.range(of: "\\bsearch", options: [.regularExpression, .caseInsensitive]) != nil }
    }

    static func verdict(_ facts: EditorFieldFacts) -> Verdict {
        guard editableRoles.contains(facts.role) else { return .refused(.notText) }
        let kind = facts.roleDescription.lowercased()
        if facts.subrole == "AXSecureTextField" || kind.contains("secure") || kind.contains("password") {
            return .refused(.secure)
        }
        if refusesApp(facts.bundleID) {
            return .refused(.launcher)
        }
        if facts.role == "AXComboBox" {
            return .refused(.comboBox)
        }
        if facts.subrole == "AXSearchField" {
            return .refused(.search)
        }
        if facts.isSingleLine,
           namesSearch([facts.roleDescription, facts.description, facts.title, facts.placeholder])
        {
            return .refused(.search)
        }
        if facts.asksWhereItStands, !facts.insideWebArea {
            return .refused(.addressBar)
        }
        guard facts.valueSettable || facts.rangeSettable else { return .refused(.notEditable) }
        return .read
    }
}

struct PlaceMemory {
    private var seen: [(element: AXUIElement, inside: Bool)] = []
    static let capacity = 8

    mutating func answer(for element: AXUIElement, walk: () -> Bool?) -> Bool {
        if let known = seen.first(where: { CFEqual($0.element, element) }) {
            return known.inside
        }
        guard let inside = walk() else { return false }
        seen.append((element, inside))
        if seen.count > Self.capacity {
            seen.removeFirst()
        }
        return inside
    }
}

final class EditorWatch {
    var changed: (String) -> Void = { _ in }
    private var observer: AppObserver?
    private var activation: NSObjectProtocol?
    private let queue: DispatchQueue

    static let notifications = [
        kAXFocusedUIElementChangedNotification, kAXValueChangedNotification,
        kAXSelectedTextChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification,
    ]

    init(queue: DispatchQueue = EditorAX.queue) {
        self.queue = queue
    }

    func start() {
        guard activation == nil else { return }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.watch(app?.processIdentifier)
            self?.changed("activated")
        }
        watch(NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }

    func stop() {
        if let activation {
            NSWorkspace.shared.notificationCenter.removeObserver(activation)
        }
        activation = nil
        observer?.invalidate()
        observer = nil
    }

    private func watch(_ pid: pid_t?) {
        guard let pid, pid != getpid(), pid != observer?.pid else { return }
        observer?.invalidate()
        guard let observer = AppObserver(pid: pid, handler: { [weak self] name, _ in self?.changed(name) }) else {
            observer = nil
            return
        }
        self.observer = observer
        queue.async {
            EditorAX.wake(pid)
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, EditorAX.timeout)
            for name in Self.notifications {
                observer.watch(name, on: app)
            }
        }
    }
}
