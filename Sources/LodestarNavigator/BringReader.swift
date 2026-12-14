import AppKit
import LodestarClipboard
import LodestarEngine
import LodestarShell
import LodestarWindows

package final class BringReader {
    package init() {}

    package struct Window {
        package let source: Bring.Source
        let pid: pid_t
        package let lines: [String]
        let folded: [String]

        init(source: Bring.Source, pid: pid_t, lines: [String], folded: [String]? = nil) {
            self.source = source
            self.pid = pid
            self.lines = lines
            self.folded = folded ?? lines.map(Bring.fold)
        }
    }

    private let queue = DispatchQueue(label: "com.vaccone.lodestar.bring", qos: .userInitiated)
    private var generation = 0
    package private(set) var windows: [Window] = []
    package private(set) var reading = false
    package var onUpdate: (() -> Void)?

    private static let textRoles: Set<String> = [
        "AXStaticText", "AXTextArea", "AXTextField", "AXHeading", "AXLink", "AXCell",
    ]
    private static let skipRoles: Set<String> = ["AXMenuBar", "AXMenu", "AXScrollBar"]
    private static let nodeBudget = 20000
    private static let windowSeconds = 1.2
    private static let tailLines = 3000

    package func start(front: pid_t, excluded: Set<String> = [], patterns: [String] = []) {
        generation += 1
        let expected = generation
        lock.withLock { live = expected }
        windows = []
        reading = true
        let regular = Self.regularApps(excluding: getpid(), apps: Clipboard.passwordApps.union(excluded))
        queue.async { [weak self] in
            let order = Self.appOrder(regular)
            let app = AXUIElementCreateApplication(front)
            AXUIElementSetMessagingTimeout(app, 0.25)
            let focused = AX.element(app, kAXFocusedWindowAttribute as String)
            let excludedText = patterns.map { $0.lowercased() }.filter { !$0.isEmpty }
            for (rank, pid) in order.enumerated() {
                guard let self, isCurrent(expected) else { return }
                Self.read(pid: pid, rank: rank, skipping: focused, excludedText: excludedText,
                          stillWanted: { self.isCurrent(expected) })
                { window in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, generation == expected else { return }
                        windows.append(window)
                        onUpdate?()
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == expected else { return }
                reading = false
                onUpdate?()
            }
        }
    }

    func stop() {
        generation += 1
        lock.withLock { live = generation }
        windows = []
        reading = false
    }

    private let lock = NSLock()
    private var live = 0
    private func isCurrent(_ expected: Int) -> Bool {
        lock.withLock { live == expected }
    }

    static func regularApps(excluding own: pid_t, apps: Set<String>) -> Set<pid_t> {
        Set(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
            .filter { !apps.contains($0.bundleIdentifier?.lowercased() ?? "") }
            .map(\.processIdentifier))
    }

    static func appOrder(_ regular: Set<pid_t>) -> [pid_t] {
        var order: [pid_t] = []
        let stacked = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] ?? []
        for info in stacked {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  regular.contains(pid), !order.contains(pid) else { continue }
            order.append(pid)
        }
        for pid in regular where !order.contains(pid) {
            order.append(pid)
        }
        return order
    }

    private static func read(pid: pid_t, rank: Int, skipping focused: AXUIElement?, excludedText: [String],
                             stillWanted: () -> Bool, deliver: (Window) -> Void)
    {
        let running = NSRunningApplication(processIdentifier: pid)
        let name = running?.localizedName ?? "App"
        if let bundle = running?.bundleURL, AXWarmer.isChromiumBrowser(bundle) {
            _ = AXWarmer.warm(pid)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        for window in AX.elements(app, kAXWindowsAttribute as String) ?? [] {
            guard stillWanted() else { return }
            if let focused, CFEqual(window, focused) {
                continue
            }
            if AX.bool(window, kAXMinimizedAttribute as String) == true {
                continue
            }
            var texts: [String] = []
            var nodes = 0
            let deadline = ContinuousClock.now + .seconds(windowSeconds)
            walk(window, into: &texts, nodes: &nodes, depth: 0, deadline: deadline, stillWanted: stillWanted)
            var lines = Bring.lines(of: texts.joined(separator: "\n"))
            if lines.count > tailLines {
                lines = Array(lines.suffix(tailLines))
            }
            if !excludedText.isEmpty {
                lines = lines.filter { line in
                    let lower = line.lowercased()
                    return !excludedText.contains { lower.contains($0) }
                }
            }
            guard !lines.isEmpty else { continue }
            let title = AX.string(window, kAXTitleAttribute as String) ?? ""
            deliver(Window(source: Bring.Source(app: name, window: title, rank: rank), pid: pid, lines: lines))
        }
    }

    private static func walk(_ element: AXUIElement, into texts: inout [String], nodes: inout Int,
                             depth: Int, deadline: ContinuousClock.Instant,
                             stillWanted: () -> Bool)
    {
        guard nodes < nodeBudget, depth < 60, ContinuousClock.now < deadline else { return }
        if nodes & 31 == 0, !stillWanted() {
            return
        }
        nodes += 1
        let role = AX.string(element, kAXRoleAttribute as String) ?? ""
        if skipRoles.contains(role) {
            return
        }
        if role == "AXTextField" || role == "AXTextArea",
           AX.string(element, kAXSubroleAttribute as String) == "AXSecureTextField"
        {
            return
        }
        if textRoles.contains(role) {
            if let value = AX.string(element, kAXValueAttribute as String), !value.isEmpty {
                texts.append(value)
                // An AX text area or field's value holds all its text; its children only repeat it.
                if role == "AXTextArea" || role == "AXTextField" {
                    return
                }
            } else if let title = AX.string(element, kAXTitleAttribute as String), !title.isEmpty {
                texts.append(title)
            }
        }
        for child in AX.elements(element, kAXChildrenAttribute as String) ?? [] {
            walk(child, into: &texts, nodes: &nodes, depth: depth + 1, deadline: deadline, stillWanted: stillWanted)
        }
    }
}
