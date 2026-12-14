import Foundation
import LodestarCore

package enum AlertSound {
    package static let name = "Lodestar"
    package static let selectionKey = "com.apple.sound.beep.sound"

    static var directory: URL {
        Paths.userHome
            .appendingPathComponent("Library/Sounds", isDirectory: true)
    }

    package static var installed: URL {
        directory.appendingPathComponent("\(name).aiff")
    }

    static var bundled: URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: "aiff") {
            return url
        }
        #if DEBUG
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let dev = root.appendingPathComponent("packaging/\(name).aiff")
            if FileManager.default.fileExists(atPath: dev.path) {
                return dev
            }
        #endif
        return nil
    }

    @discardableResult
    static func install(from source: URL, into directory: URL) -> String {
        let fm = FileManager.default
        let target = directory.appendingPathComponent(source.lastPathComponent)
        guard let fresh = try? Data(contentsOf: source) else { return "unreadable" }
        if let current = try? Data(contentsOf: target), current == fresh {
            return "current"
        }
        let existed = fm.fileExists(atPath: target.path)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try DurableFile.write(fresh, to: target)
        } catch {
            return "failed: \(error)"
        }
        return existed ? "replaced" : "installed"
    }

    package static func installAtBoot() {
        guard let source = bundled else { return }
        DispatchQueue.global(qos: .utility).async {
            let outcome = install(from: source, into: directory)
            Log.info("alert-sound", ["file": installed.path, "outcome": outcome])
        }
    }

    package static func isSelected(_ file: URL, selection: String?) -> Bool {
        guard let selection else { return false }
        return URL(fileURLWithPath: selection).standardizedFileURL.path
            == file.standardizedFileURL.path
    }

    package static func currentSelection() -> String? {
        CFPreferencesCopyValue(selectionKey as CFString, kCFPreferencesAnyApplication,
                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
    }

    package static func resetSelection() {
        CFPreferencesSetValue(selectionKey as CFString, nil, kCFPreferencesAnyApplication,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser,
                                 kCFPreferencesAnyHost)
    }

    static func remove() {
        if isSelected(installed, selection: currentSelection()) {
            resetSelection()
        }
        Log.attemptUnlessAbsent("alert-sound: could not remove the installed sound") {
            try FileManager.default.removeItem(at: installed)
        }
    }
}
