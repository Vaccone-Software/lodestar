import AppKit
import LodestarCore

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
