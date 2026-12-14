import AppKit

package final class FrontmostApp {
    package struct App: Equatable {
        package let pid: pid_t
        package let bundleID: String?
        package let name: String?
    }

    package static let shared = FrontmostApp()

    package private(set) var current: App?
    private var activation: NSObjectProtocol?

    private init() {
        current = NSWorkspace.shared.frontmostApplication.map(Self.app)
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.current = Self.app(app)
        }
    }

    private static func app(_ app: NSRunningApplication) -> App {
        App(pid: app.processIdentifier, bundleID: app.bundleIdentifier, name: app.localizedName)
    }
}
