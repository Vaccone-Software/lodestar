import AppKit
import LodestarCore
import Stoic
import StoicProcess

enum SystemEvents {
    private static let lock = NSLock()
    private static var _heldBack = 0
    static var heldBack: Int {
        lock.withLock { _heldBack }
    }

    private static func held() -> Bool {
        guard TestRun.active else { return false }
        lock.withLock { _heldBack += 1 }
        return true
    }

    static func post(_ event: CGEvent?, tap: CGEventTapLocation) {
        guard let event, !held() else { return }
        event.post(tap: tap)
    }

    static func post(_ event: CGEvent?, toPid pid: pid_t) {
        guard let event, !held() else { return }
        event.postToPid(pid)
    }

    static func warp(_ point: CGPoint) {
        guard !held() else { return }
        CGWarpMouseCursorPosition(point)
    }

    @discardableResult
    static func open(_ url: URL) -> Bool {
        guard !held() else { return false }
        return NSWorkspace.shared.open(url)
    }

    static func open(_ urls: [URL], withApplicationAt application: URL,
                     configuration: NSWorkspace.OpenConfiguration,
                     completionHandler: ((NSRunningApplication?, Error?) -> Void)? = nil)
    {
        guard !held() else { return }
        NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: configuration,
                                completionHandler: completionHandler)
    }

    static func openApplication(at application: URL, configuration: NSWorkspace.OpenConfiguration,
                                completionHandler: ((NSRunningApplication?, Error?) -> Void)? = nil)
    {
        guard !held() else { return }
        NSWorkspace.shared.openApplication(at: application, configuration: configuration,
                                           completionHandler: completionHandler)
    }

    static let pasteboard: NSPasteboard = TestRun.active
        ? NSPasteboard(name: NSPasteboard.Name("lodestar.test.\(ProcessInfo.processInfo.processIdentifier)"))
        : .general

    struct Held: Error {}

    static func run(_ command: Command, timeout: Duration) throws -> ProcessResult {
        if held() {
            throw Held()
        }
        return try Programs.runBlocking(command, timeout: timeout).get()
    }

    static func start(_ command: Command, timeout: Duration, what: String) throws {
        if held() {
            throw Held()
        }
        let child = try ChildProcess.start(command)
        Task(priority: .utility) {
            do {
                let exit = try await withTimeout(timeout, label: what) { try await child.waitForExit() }
                if !exit.succeeded {
                    Log.error("\(what): \(exit)")
                }
            } catch {
                await child.stop()
                Log.error("\(what): still running after \(timeout), stopped")
            }
        }
    }

    static func spawnDetached(_ arguments: [String]) -> ChildProcess? {
        if held() {
            return nil
        }
        return DetachedProcess.spawn(arguments)
    }

    static func activateLodestar() {
        guard !held() else { return }
        NSApp.activate(ignoringOtherApps: true)
    }

    static func reveal(_ urls: [URL]) {
        guard !held() else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    static func activate(_ app: NSRunningApplication) {
        guard !held() else { return }
        if #available(macOS 14.0, *) {
            app.activate()
        } else {
            app.activate(options: [.activateIgnoringOtherApps])
        }
    }
}

enum TestKeys {
    static let marker = "LODESTAR-TOOK-THE-KEYS"
    private static var watching = false

    @MainActor weak static var holder: NSWindow?

    @MainActor static func give(_ window: NSWindow) {
        guard holder !== window else { return }
        let previous = holder
        holder = window
        if let previous {
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: previous)
        }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }

    @MainActor static func release(_ window: NSWindow) {
        guard holder === window else { return }
        holder = nil
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    }

    @MainActor static func watch() {
        guard TestRun.active, !watching else { return }
        watching = true
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil,
                                               queue: nil)
        { note in
            guard let window = note.object as? NSWindow, NSApp.keyWindow === window else { return }
            let line = "\(marker) \(type(of: window)) \"\(window.title)\"\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
    }
}
