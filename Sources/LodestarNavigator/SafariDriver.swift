import AppKit
import ApplicationServices
import Foundation
import LodestarConfig
import LodestarCore
import LodestarShell
import LodestarWindows
import Stoic
import StoicProcess
import Synchronization

final class SafariDriver: Sendable {
    static let shared = SafariDriver()

    private let queue = DispatchQueue(label: "com.vaccone.lodestar.safari-profiles", qos: .userInitiated)
    private let known: Mutex<[SafariProfiles.MenuProfile]?>
    private let file = Paths.data.appendingPathComponent("safari-profiles.json")

    private init() {
        known = Mutex(Self.load(from: file))
    }

    private static func load(from file: URL) -> [SafariProfiles.MenuProfile]? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            return nil
        }
        do {
            return try JSONDecoder().decode([SafariProfiles.MenuProfile].self, from: data)
        } catch {
            Log.warning("safari: \(file.lastPathComponent) unreadable, read again when Safari runs",
                        ["error": "\(error)"])
            return nil
        }
    }

    func listing() -> ProfileListing {
        guard let menu = known.withLock({ $0 }) else { return .notSeen }
        return .profiles(menu.map { ListedProfile(name: $0.name, locator: $0.identifier) })
    }

    @discardableResult
    private func remember(_ menu: [SafariProfiles.MenuProfile]) -> Bool {
        guard !menu.isEmpty else { return false }
        let changed = known.withLock { current -> Bool in
            guard current != menu else { return false }
            current = menu
            return true
        }
        if changed {
            do {
                try DurableFile.save(JSONEncoder().encode(menu), to: file, as: "safari profiles")
            } catch {
                Log.error("safari: could not encode its profiles", ["error": "\(error)"])
            }
        }
        return changed
    }

    private struct RefreshState {
        var busy = false
        var lastPid: pid_t = 0
        var lastAt: ContinuousClock.Instant?
    }

    private let refreshing = Mutex(RefreshState())
    private static let refreshCooldown: TimeInterval = 60

    func refresh(then: @escaping () -> Void) {
        guard let pid = Self.runningPid(),
              refreshing.withLock({ state -> Bool in
                  guard !state.busy else { return false }
                  if state.lastPid == pid, let last = state.lastAt, last.secondsElapsed < Self.refreshCooldown {
                      return false
                  }
                  state.busy = true
                  return true
              }) else { return }
        queue.async { [self] in
            defer {
                refreshing.withLock { state in
                    state.busy = false
                    state.lastPid = pid
                    state.lastAt = ContinuousClock.now
                }
            }
            let app = AXUIElementCreateApplication(pid)
            _ = pollUntil(timeout: .seconds(6), every: .milliseconds(250)) {
                let items = Self.menuItems(app)
                let menu = SafariProfiles.menuProfiles(fromIdentifiers: Array(items.keys))
                if !menu.isEmpty {
                    remember(menu)
                    return true
                }
                // File menu is populated; Safari simply has no additional profiles configured.
                return items[SafariProfiles.newTabMenuID] != nil
            }
            DispatchQueue.main.async(execute: then)
        }
    }

    func open(profile name: String, url: String?, completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            let opened = perform(profile: name, url: url)
            DispatchQueue.main.async { completion(opened) }
        }
    }

    private func perform(profile name: String, url: String?) -> Bool {
        if let url, !SafariProfiles.mayType(url) {
            Log.error("safari: a javascript: link is never typed into the address field")
            return false
        }
        guard let app = launched() else {
            Log.error("safari: did not list its profiles in time")
            return false
        }
        let items = Self.menuItems(app)
        let profiles = SafariProfiles.menuProfiles(fromIdentifiers: Array(items.keys))
        remember(profiles)
        let wanted = name.lowercased()
        guard let profile = profiles.first(where: { $0.name.lowercased() == wanted }) else {
            Log.error("safari: no profile named '\(name)'")
            return false
        }
        let names = profiles.map(\.name)
        let before = Self.windows(app)
        let own = before.filter {
            SafariProfiles.profile(ofTitle: Self.string($0, kAXTitleAttribute) ?? "", among: names)?
                .lowercased() == wanted
        }
        if let url, let window = own.first, let newTab = items[SafariProfiles.newTabMenuID],
           let opened = self.newTab(in: window, pressing: newTab, url: url)
        {
            return opened
        }
        guard let item = items[profile.identifier],
              AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
        else {
            Log.error("safari: could not press New \(profile.name) Window")
            return false
        }
        var field: AXUIElement?
        _ = pollUntil(timeout: .seconds(3), every: .milliseconds(25)) {
            let fresh = Self.windows(app).first { window in
                !before.contains { CFEqual($0, window) }
                    && SafariProfiles.profile(ofTitle: Self.string(window, kAXTitleAttribute) ?? "",
                                              among: names)?.lowercased() == wanted
            }
            field = fresh.flatMap { Self.addressField($0) }
            return field != nil
        }
        guard let field else {
            Log.error("safari: no \(profile.name) window appeared")
            return false
        }
        guard let url else { return true }
        return Self.type(url, into: field)
    }

    /// A new tab needs both a new tab button and a new address field: an empty field proves nothing (Start Page is empty).
    private func newTab(in window: AXUIElement, pressing item: AXUIElement, url: String) -> Bool? {
        let tabsBefore = Self.tabCount(window)
        guard tabsBefore > 0, let fieldBefore = Self.addressField(window) else {
            Log.info("safari: the window shows no tabs, so a new window instead")
            return nil
        }
        // File ▸ New Tab acts on Safari's main window; setting kAXMain picks it without bringing Safari forward.
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
            Log.error("safari: could not press New Tab")
            return false
        }
        var field: AXUIElement?
        _ = pollUntil(timeout: .milliseconds(1500), every: .milliseconds(20)) {
            let currentTabs = Self.tabs(window)
            guard currentTabs.count > tabsBefore,
                  let current = Self.addressField(window, tabs: currentTabs),
                  !CFEqual(fieldBefore, current) else { return false }
            field = current
            return true
        }
        guard let field else {
            Log.error("safari: the new tab did not appear")
            return false
        }
        return Self.type(url, into: field)
    }

    private func launched() -> AXUIElement? {
        if Self.runningPid() == nil {
            do {
                try SystemEvents.start(Programs.quiet("/usr/bin/open", ["-g", "-a", "Safari"]),
                                       timeout: .seconds(30), what: "safari: open")
            } catch {
                Log.error("safari: open failed: \(error)")
                return nil
            }
        }
        // Safari lists its profiles in the menu about two seconds after launch; six seconds covers it.
        var listing: AXUIElement?
        _ = pollUntil(timeout: .seconds(6), every: .milliseconds(50)) {
            guard let pid = Self.runningPid() else { return false }
            let app = AXUIElementCreateApplication(pid)
            guard !SafariProfiles.menuProfiles(fromIdentifiers: Array(Self.menuItems(app).keys)).isEmpty
            else { return false }
            listing = app
            return true
        }
        return listing
    }

    private static func runningPid() -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Browser.safari.bundleID)
            .first { !$0.isTerminated }?.processIdentifier
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        AX.string(element, attribute)
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        AX.elements(element, kAXChildrenAttribute) ?? []
    }

    private static func find(_ element: AXUIElement, depth: Int,
                             _ matches: (AXUIElement) -> Bool) -> [AXUIElement]
    {
        var found = matches(element) ? [element] : []
        guard depth > 0 else { return found }
        for child in children(element) {
            found += find(child, depth: depth - 1, matches)
        }
        return found
    }

    private static let menuItemAttributes = [kAXIdentifierAttribute, kAXChildrenAttribute]

    private static func collectMenuItems(_ element: AXUIElement, depth: Int, into items: inout [String: AXUIElement]) {
        let values = AX.copyMultiple(element, menuItemAttributes)
        if let identifier = values?[0] as? String,
           identifier == SafariProfiles.newTabMenuID
           || identifier.contains("Window?isDefaultProfile=")
        {
            items[identifier] = items[identifier] ?? element
        }
        guard depth > 0, let children = values?[1] as? [AXUIElement] else { return }
        for child in children {
            collectMenuItems(child, depth: depth - 1, into: &items)
        }
    }

    private static func menuItems(_ app: AXUIElement) -> [String: AXUIElement] {
        guard let menuBar = AX.element(app, kAXMenuBarAttribute) else { return [:] }
        // New Tab and New <Profile> Window live under the File menu (menu bar index 2: Apple, Safari, File).
        // Walking only the File menu avoids traversing Bookmarks and History (which can hold thousands of items).
        let topMenus = children(menuBar)
        var items: [String: AXUIElement] = [:]
        if let fileMenu = topMenus.first(where: { string($0, kAXTitleAttribute) == "File" })
            ?? (topMenus.count > 2 ? topMenus[2] : nil)
        {
            collectMenuItems(fileMenu, depth: 4, into: &items)
            if !items.isEmpty {
                return items
            }
        }
        // Fallback for localized menu titles if index 2 wasn't File.
        for menu in topMenus.dropFirst(1).prefix(3) {
            collectMenuItems(menu, depth: 4, into: &items)
            if !items.isEmpty {
                return items
            }
        }
        return items
    }

    private static func windows(_ app: AXUIElement) -> [AXUIElement] {
        AX.elements(app, kAXWindowsAttribute) ?? []
    }

    private static func toolbar(_ window: AXUIElement) -> AXUIElement? {
        children(window).first { string($0, kAXRoleAttribute) == kAXToolbarRole }
    }

    private static func tabs(_ window: AXUIElement) -> [AXUIElement] {
        guard let toolbar = toolbar(window) else { return [] }
        return find(toolbar, depth: 4) { string($0, kAXSubroleAttribute) == SafariProfiles.tabButtonSubrole }
    }

    private static func tabCount(_ window: AXUIElement) -> Int {
        tabs(window).count
    }

    private static func addressField(_ window: AXUIElement, tabs precomputedTabs: [AXUIElement]? = nil) -> AXUIElement? {
        let isField = { (element: AXUIElement) in
            string(element, kAXIdentifierAttribute) == SafariProfiles.addressFieldID
        }
        let tabButtons = precomputedTabs ?? tabs(window)
        if let active = tabButtons.first(where: {
            SafariProfiles.isActiveTab(identifier: string($0, kAXIdentifierAttribute))
        }), let field = children(active).first(where: isField) {
            return field
        }
        guard let toolbar = toolbar(window) else { return nil }
        return find(toolbar, depth: 6, isField).first
    }

    private static func type(_ url: String, into field: AXUIElement) -> Bool {
        guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, url as CFString) == .success,
              AXUIElementPerformAction(field, "AXConfirm" as CFString) == .success
        else {
            Log.error("safari: the address field would not take the page")
            return false
        }
        return true
    }
}
