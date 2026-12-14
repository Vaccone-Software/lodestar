import AppKit
import Foundation
import LodestarConfig
import LodestarCore
import Stoic
import Synchronization
import UniformTypeIdentifiers

package final class InstalledBrowsers: Sendable {
    package static let shared = InstalledBrowsers()

    private let found = Mutex<[InstalledBrowser]>([])
    private let keys: Mutex<[String: Character]>
    private let asking = Mutex(false)
    private let file = Paths.data.appendingPathComponent("browser-keys.json")
    private let queue = DispatchQueue(label: "lodestar.installed-browsers", qos: .utility)

    private init() {
        keys = Mutex(Self.loadKeys(from: Paths.data.appendingPathComponent("browser-keys.json")))
    }

    package var browsers: [InstalledBrowser] {
        found.withLock { $0 }
    }

    var browserKeys: [String: Character] {
        keys.withLock { $0 }
    }

    package func refresh() {
        guard asking.withLock({ busy in
            if busy {
                return false
            }
            busy = true
            return true
        }) else { return }
        queue.async { [self] in
            let answer = Self.ask()
            // An empty answer is LaunchServices not answering, not a Mac without browsers.
            if !answer.isEmpty {
                found.withLock { $0 = answer }
                remember(answer)
            }
            asking.withLock { $0 = false }
        }
    }

    private func remember(_ answer: [InstalledBrowser]) {
        let order = BrowserKeys.rankOrder(answer)
        let next = keys.withLock { current -> [String: Character] in
            current = BrowserKeys.assign(current, to: order)
            return current
        }
        guard Self.loadKeys(from: file) != next else { return }
        do {
            try DurableFile.save(JSONEncoder().encode(next.mapValues(String.init)), to: file, as: "browser keys")
        } catch {
            Log.error("browsers: could not encode their keys", ["error": "\(error)"])
        }
    }

    private static func loadKeys(from file: URL) -> [String: Character] {
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        var taken = Set<Character>()
        var keys: [String: Character] = [:]
        for (id, text) in decoded.sorted(by: { $0.key < $1.key }) {
            guard text.count == 1, let key = text.first, BrowserKeys.order.contains(key),
                  taken.insert(key).inserted else { continue }
            keys[id] = key
        }
        return keys
    }

    private static func ask() -> [InstalledBrowser] {
        let workspace = NSWorkspace.shared
        guard let https = URL(string: "https://example.com") else { return [] }
        let html = Set(workspace.urlsForApplications(toOpen: UTType.html).map(\.standardizedFileURL.path))
        var seen = Set<String>()
        var answer: [InstalledBrowser] = []
        for app in workspace.urlsForApplications(toOpen: https) where html.contains(app.standardizedFileURL.path) {
            guard let bundleID = Bundle(url: app)?.bundleIdentifier,
                  bundleID != Lodestar.bundleID,
                  isInstalled(app.standardizedFileURL.path),
                  seen.insert(bundleID).inserted else { continue }
            let preferred = workspace.urlForApplication(withBundleIdentifier: bundleID)
                .flatMap { isInstalled($0.standardizedFileURL.path) ? $0 : nil } ?? app
            let shown = FileManager.default.displayName(atPath: preferred.path)
            let name = shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
            answer.append(InstalledBrowser(bundleID: bundleID, name: name))
        }
        return answer
    }

    /// Safari answers from the system cryptex, not from an Applications folder.
    static func isInstalled(_ path: String) -> Bool {
        let roots = ["/Applications/", Paths.userHome.appendingPathComponent("Applications").path + "/",
                     "/System/Applications/", "/System/Volumes/Preboot/Cryptexes/"]
        return roots.contains { path.hasPrefix($0) }
    }
}
