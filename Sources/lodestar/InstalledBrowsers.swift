import AppKit
import Foundation
import LodestarCore
import Stoic
import Synchronization
import UniformTypeIdentifiers

/// The browsers on this Mac, found as macOS's own Default web browser list
/// finds them, and the key each was given on the picker's first step.
///
/// The rule is the list's, measured on 2026-11-30: an app LaunchServices
/// says opens both https links and HTML. Apple documents no rule and vets no
/// app, so an Electron app that declares both (T3 Code) is a browser here as
/// it is in System Settings. Three things are left out that the list shows:
/// Lodestar itself (handing a link back to Lodestar is a closed circuit),
/// copies outside the Applications folders (a test browser in a cache, an
/// old build in a project folder), and every copy but one of a bundle id.
///
/// LaunchServices is an XPC call that has stalled the main thread before,
/// so it is asked on a queue of its own and its answer kept; the main
/// thread only ever reads what was kept.
final class InstalledBrowsers: Sendable {
    static let shared = InstalledBrowsers()

    private let found = Mutex<[InstalledBrowser]>([])
    private let keys: Mutex<[String: Character]>
    private let asking = Mutex(false)
    private let file = Paths.data.appendingPathComponent("browser-keys.json")
    private let queue = DispatchQueue(label: "lodestar.installed-browsers", qos: .utility)

    private init() {
        keys = Mutex(Self.loadKeys(from: Paths.data.appendingPathComponent("browser-keys.json")))
    }

    /// What was found when last asked.
    var browsers: [InstalledBrowser] { found.withLock { $0 } }

    /// Each browser's key on this Mac, by bundle id.
    var browserKeys: [String: Character] { keys.withLock { $0 } }

    /// Ask LaunchServices again, off the main thread. One question at a
    /// time.
    func refresh() {
        guard asking.withLock({ busy in
            if busy { return false }
            busy = true
            return true
        }) else { return }
        queue.async { [self] in
            let answer = Self.ask()
            // An empty answer is LaunchServices not answering, not a Mac
            // with no browser: the last answer stands.
            if !answer.isEmpty {
                found.withLock { $0 = answer }
                remember(answer)
            }
            asking.withLock { $0 = false }
        }
    }

    /// Give every browser found a key, keeping the ones already given, and
    /// write them down when one is new. The browsers whose profiles
    /// Lodestar reads come first, so on a fresh Mac they take the home row's
    /// first keys; the others follow by name.
    private func remember(_ answer: [InstalledBrowser]) {
        let order = BrowserKeys.rankOrder(answer)
        let next = keys.withLock { current -> [String: Character] in
            current = BrowserKeys.assign(current, to: order)
            return current
        }
        guard Self.loadKeys(from: file) != next else { return }
        do {
            DurableFile.save(try JSONEncoder().encode(next.mapValues(String.init)), to: file, as: "browser keys")
        } catch {
            Log.error("browsers: could not encode their keys", ["error": "\(error)"])
        }
    }

    private static func loadKeys(from file: URL) -> [String: Character] {
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        // Only the keys Lodestar gives, once each: a hand-edited digit or
        // capital could never be pressed, and a key twice would hide one.
        var taken = Set<Character>()
        var keys: [String: Character] = [:]
        for (id, text) in decoded.sorted(by: { $0.key < $1.key }) {
            guard text.count == 1, let key = text.first, BrowserKeys.order.contains(key),
                  taken.insert(key).inserted else { continue }
            keys[id] = key
        }
        return keys
    }

    /// The question itself: https handlers that also open HTML, filtered.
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
            // The copy LaunchServices itself would open, when it is one of
            // the installed ones; this one otherwise.
            let preferred = workspace.urlForApplication(withBundleIdentifier: bundleID)
                .flatMap { isInstalled($0.standardizedFileURL.path) ? $0 : nil } ?? app
            let shown = FileManager.default.displayName(atPath: preferred.path)
            let name = shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
            answer.append(InstalledBrowser(bundleID: bundleID, name: name))
        }
        return answer
    }

    /// Where an installed app lives: the Applications folders, and the
    /// system's own (Safari answers from the system's cryptex).
    static func isInstalled(_ path: String) -> Bool {
        let roots = ["/Applications/", Paths.userHome.appendingPathComponent("Applications").path + "/",
                     "/System/Applications/", "/System/Volumes/Preboot/Cryptexes/"]
        return roots.contains { path.hasPrefix($0) }
    }
}
