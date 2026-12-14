import AppKit
import LodestarCore
import Stoic
import StoicProcess

package enum SystemEvents {
    package static let ownMark: Int64 = 0x4C4F_4445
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

    package static func post(_ event: CGEvent?, tap: CGEventTapLocation) {
        guard let event, !held() else { return }
        event.post(tap: tap)
    }

    package static func post(_ event: CGEvent?, toPid pid: pid_t) {
        guard let event, !held() else { return }
        event.postToPid(pid)
    }

    package static func warp(_ point: CGPoint) {
        guard !held() else { return }
        CGWarpMouseCursorPosition(point)
    }

    @discardableResult
    package static func open(_ url: URL) -> Bool {
        guard !held() else { return false }
        return NSWorkspace.shared.open(url)
    }

    package static func open(_ urls: [URL], withApplicationAt application: URL,
                             configuration: NSWorkspace.OpenConfiguration,
                             completionHandler: ((NSRunningApplication?, Error?) -> Void)? = nil)
    {
        guard !held() else { return }
        NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: configuration,
                                completionHandler: completionHandler)
    }

    package static func openApplication(at application: URL, configuration: NSWorkspace.OpenConfiguration,
                                        completionHandler: ((NSRunningApplication?, Error?) -> Void)? = nil)
    {
        guard !held() else { return }
        NSWorkspace.shared.openApplication(at: application, configuration: configuration,
                                           completionHandler: completionHandler)
    }

    package static let pasteboard: NSPasteboard = TestRun.active
        ? NSPasteboard(name: NSPasteboard.Name("lodestar.test.\(ProcessInfo.processInfo.processIdentifier)"))
        : .general

    package struct Held: Error {}

    package static func run(_ command: Command, timeout: Duration) throws -> ProcessResult {
        if held() {
            throw Held()
        }
        return try Programs.runBlocking(command, timeout: timeout).get()
    }

    package static func start(_ command: Command, timeout: Duration, what: String) throws {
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

    package static func spawnDetached(_ arguments: [String]) -> ChildProcess? {
        if held() {
            return nil
        }
        return DetachedProcess.spawn(arguments)
    }

    package static func activateLodestar() {
        guard !held() else { return }
        NSApp.activate(ignoringOtherApps: true)
    }

    package static func reveal(_ urls: [URL]) {
        guard !held() else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    package static func activate(_ app: NSRunningApplication) {
        guard !held() else { return }
        if #available(macOS 14.0, *) {
            app.activate()
        } else {
            app.activate(options: [.activateIgnoringOtherApps])
        }
    }
}
