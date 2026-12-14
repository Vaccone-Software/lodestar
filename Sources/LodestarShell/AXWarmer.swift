import AppKit
import ApplicationServices
import Foundation
import LodestarWindows
import Stoic
import Synchronization

/// Chromium and Electron build their AX tree lazily and drop it after idle minutes, so re-assert on every focus.
package enum AXWarmer {
    private static let interval: Duration = .seconds(30)
    private static let timeout: Float = 0.25
    private static var warmedAt: [pid_t: AnyClock.Instant] = [:]
    private static let lock = NSLock()
    private static let queue = DispatchQueue(label: "lodestar.axwarm", qos: .utility)

    package static func warmAside(_ pid: pid_t) {
        queue.async { warm(pid) }
    }

    @discardableResult
    package static func warm(_ pid: pid_t, hung: HungApps = .shared) -> Bool {
        let now = Ambient.current.clock.now
        lock.lock()
        warmedAt = warmedAt.filter { $0.value.duration(to: now) < interval }
        guard warmedAt[pid] == nil else {
            lock.unlock()
            return false
        }
        warmedAt[pid] = now
        lock.unlock()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        guard ask(app, pid: pid, hung: hung) else {
            lock.withLock { warmedAt[pid] = nil }
            return false
        }
        return true
    }

    /// Chromium browsers refuse AXManualAccessibility (-25205); AXEnhancedUserInterface builds their tree.
    /// AXEnhancedUserInterface makes macOS animate AX window moves; AXWindow drops it around each move.
    @discardableResult
    package static func ask(_ app: AXUIElement, pid: pid_t, hung: HungApps = .shared) -> Bool {
        guard !hung.skips(app) else { return false }
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL, isChromiumBrowser(bundle) {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        return true
    }

    private static let browserBundles = Mutex<[String: Bool]>([:])

    package static func isChromiumBrowser(_ bundle: URL) -> Bool {
        if let known = browserBundles.withLock({ $0[bundle.path] }) {
            return known
        }
        let frameworks = bundle.appendingPathComponent("Contents/Frameworks")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: frameworks.path)) ?? []
        var chromium = false
        if !names.contains("Electron Framework.framework") {
            for name in names where name.hasSuffix(" Framework.framework") {
                let versions = frameworks.appendingPathComponent(name).appendingPathComponent("Versions")
                for version in (try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? [] {
                    let helpers = versions.appendingPathComponent(version).appendingPathComponent("Helpers")
                    let apps = (try? FileManager.default.contentsOfDirectory(atPath: helpers.path)) ?? []
                    if apps.contains(where: { $0.hasSuffix("Helper (Renderer).app") }) {
                        chromium = true
                    }
                }
            }
        }
        browserBundles.withLock { $0[bundle.path] = chromium }
        return chromium
    }
}
