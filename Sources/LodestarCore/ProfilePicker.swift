import Foundation

/// A browser on this Mac, found the way macOS's own Default web browser
/// list finds them: an app LaunchServices says opens both https links and
/// HTML (measured 2026-11-30: the list in System Settings is exactly that
/// set, an Electron app such as T3 Code among them). Apple documents no rule
/// and vets none of it, so a browser here is what the app declares.
public struct InstalledBrowser: Equatable, Sendable {
    public let bundleID: String
    /// The app's name as Finder shows it, `.app` dropped.
    public let name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }

    /// The browser, when it is one whose profiles Lodestar can read.
    public var browser: Browser? { Browser(bundleID: bundleID) }
}

/// A browser's key on the picker's first step: the home row, then the rows
/// above and below, given to a browser the first time it is seen and kept
/// (the shell remembers them), so a key never moves when another browser is
/// installed. Not a mnemonic: a name's first letter collides as soon as two
/// browsers share it, and the home row is where the hand already is.
public enum BrowserKeys {
    public static let order: [Character] = Array("asdfghjklqwertyuiopzxcvbnm")

    /// `existing` with a key for every one of `bundleIDs` that has none yet,
    /// each the first not taken, in the order given. A key once given is
    /// never taken back, even from a browser no longer installed, so the
    /// browser keeps it when it returns.
    /// The order new keys are given in: the browsers whose profiles
    /// Lodestar reads, in their own order, then every other by name.
    public static func rankOrder(_ browsers: [InstalledBrowser]) -> [String] {
        let rank: (InstalledBrowser) -> Int = { found in
            found.browser.flatMap { Browser.allCases.firstIndex(of: $0) } ?? Browser.allCases.count
        }
        return browsers
            .sorted { (rank($0), $0.name.lowercased()) < (rank($1), $1.name.lowercased()) }
            .map(\.bundleID)
    }

    public static func assign(_ existing: [String: Character], to bundleIDs: [String]) -> [String: Character] {
        var keys = existing
        var taken = Set(keys.values)
        for id in bundleIDs where keys[id] == nil {
            guard let free = order.first(where: { !taken.contains($0) }) else { break }
            keys[id] = free
            taken.insert(free)
        }
        return keys
    }
}

/// Choosing where a link opens in two steps: the browser, then one of its
/// profiles.
///
/// One flat list ran out of keys at nine, and a Mac with Brave, Safari and
/// Firefox has more profiles than that; past nine they could not be reached
/// at all. Split by browser, each list is short. A browser's key is the one
/// it was given on this Mac (`BrowserKeys`), and a profile's key is its place
/// in its browser's own list. The default browser comes first and takes ⏎.
///
/// Open in also lists browsers whose profiles Lodestar cannot read (Mullvad,
/// Tor, a browser whose profiles macOS keeps from Lodestar): choosing one is
/// choosing it, at once, and the link opens there as it is. A rule or a pin
/// has to name a profile, so their pickers never list those.
///
/// A state machine with no AppKit in it: the card above translates keys and
/// draws what `rendering` returns.
public struct ProfilePicker: Equatable {
    /// What the empty choice means where the picker is used.
    public enum Blank: Equatable {
        /// Every choice names a profile (a rule).
        case none
        /// A link that follows the rules and the default instead of a pin.
        case inherit
        /// The profile you were in last, in the chosen browser (Ask's Open in).
        case lastUsed
    }

    /// What was chosen.
    public enum Choice: Equatable {
        /// A profile, by canonical reference (`brave:xonar`).
        case profile(String)
        /// No pin (`Blank.inherit`).
        case inherit
        /// The profile last used in this browser (`Blank.lastUsed`).
        case lastUsed(Browser)
        /// A browser with no profiles to choose, by bundle id: the link
        /// opens in it as it is.
        case app(String)
    }

    public enum Stage: Equatable {
        case browsers
        case profiles(Browser)
    }

    /// A key, already lifted out of AppKit.
    public enum Key: Equatable {
        case character(Character)
        case enter
        case delete
        case escape
        case tab
    }

    public enum Outcome: Equatable {
        /// Still choosing.
        case stay
        /// Closed without a choice.
        case cancelled
        case chose(Choice)
    }

    /// One browser: its profiles, or none (an app).
    public struct Shelf: Equatable {
        public let bundleID: String
        public let name: String
        /// The browser, for a shelf of profiles; nil for an app.
        public let browser: Browser?
        /// Canonical reference → profile, in the list's order; empty for an app.
        public let profiles: [(key: String, profile: BrowserProfile)]
        public let key: Character?

        public var isApp: Bool { browser == nil }

        public static func == (lhs: Shelf, rhs: Shelf) -> Bool {
            lhs.bundleID == rhs.bundleID && lhs.key == rhs.key && lhs.browser == rhs.browser
                && lhs.profiles.map(\.key) == rhs.profiles.map(\.key)
        }
    }

    /// A row as the card draws it.
    public struct Item: Equatable {
        public let key: String
        public let title: String
        public let detail: String?
        public let selected: Bool
    }

    public struct Rendering: Equatable {
        public let header: String
        public let items: [Item]
        public let footer: String
    }

    /// The keys a profile takes, in order: digits first, then letters.
    public static let profileKeys: [Character] = Array("123456789abcdefghijklmnopqrstuvwxyz")

    public private(set) var stage: Stage
    public let shelves: [Shelf]
    public let blank: Blank
    /// The default browser's bundle id, which ⏎ takes on the first step.
    public let defaultBundleID: String?
    /// What is chosen now, to mark it in the lists.
    public let current: Choice?
    /// What Inherit resolves to today.
    public let inheritDetail: String?

    /// - Parameters:
    ///   - profiles: every profile Lodestar knows, by canonical reference.
    ///   - apps: the browsers on this Mac, for Open in; empty where a
    ///     profile must be chosen.
    ///   - unreadable: browsers whose profiles cannot be read right now;
    ///     their profiles are not offered, and the browser is an app.
    ///   - keys: each browser's key on this Mac, by bundle id.
    public init(profiles: [String: BrowserProfile], apps: [InstalledBrowser] = [],
                unreadable: Set<Browser> = [], defaultBundleID: String?,
                keys: [String: Character] = [:], blank: Blank, current: Choice? = nil,
                inheritDetail: String? = nil) {
        var shelves: [Shelf] = []
        var profileShelves = Set<String>()
        for browser in Browser.allCases where !unreadable.contains(browser) {
            let listed = profiles
                .filter { $0.value.browser == browser }
                .sorted { ($0.value.display.lowercased(), $0.key) < ($1.value.display.lowercased(), $1.key) }
                .map { (key: $0.key, profile: $0.value) }
            guard !listed.isEmpty else { continue }
            shelves.append(Shelf(bundleID: browser.bundleID, name: browser.label, browser: browser,
                                 profiles: listed, key: nil))
            profileShelves.insert(browser.bundleID)
        }
        for app in apps.sorted(by: { $0.name.lowercased() < $1.name.lowercased() })
        where !profileShelves.contains(app.bundleID) && !shelves.contains(where: { $0.bundleID == app.bundleID }) {
            shelves.append(Shelf(bundleID: app.bundleID, name: app.browser?.label ?? app.name,
                                 browser: nil, profiles: [], key: nil))
        }
        if let defaultBundleID, let index = shelves.firstIndex(where: { $0.bundleID == defaultBundleID }) {
            shelves.insert(shelves.remove(at: index), at: 0)
        }
        // A browser this Mac has not given a key yet takes the next free one
        // in the order the shell gives them (the browsers Lodestar reads, in
        // their own order, then the rest by name), so the key shown now is
        // the key it keeps.
        let given = BrowserKeys.assign(keys, to: BrowserKeys.rankOrder(shelves.map {
            InstalledBrowser(bundleID: $0.bundleID, name: $0.name)
        }))
        self.shelves = shelves.map {
            Shelf(bundleID: $0.bundleID, name: $0.name, browser: $0.browser, profiles: $0.profiles,
                  key: given[$0.bundleID])
        }
        self.blank = blank
        self.defaultBundleID = defaultBundleID
        self.current = current
        self.inheritDetail = inheritDetail
        // With one browser and nothing else there is nothing to choose
        // between: its profiles are the first thing shown.
        if self.shelves.count == 1, let only = self.shelves.first?.browser {
            stage = .profiles(only)
        } else {
            stage = .browsers
        }
    }

    public var isEmpty: Bool { shelves.isEmpty }

    /// What choosing a shelf does: an app is chosen, a browser shows its
    /// profiles.
    private mutating func take(_ shelf: Shelf) -> Outcome {
        guard let browser = shelf.browser else { return .chose(.app(shelf.bundleID)) }
        stage = .profiles(browser)
        return .stay
    }

    public mutating func handle(_ key: Key) -> Outcome {
        switch stage {
        case .browsers:
            switch key {
            case .escape, .tab:
                return .cancelled
            case .delete:
                return .stay
            case .enter:
                guard let first = shelves.first else { return .stay }
                return take(first)
            case .character(let typed):
                let lowered = Character(typed.lowercased())
                if lowered == "0", blank == .inherit { return .chose(.inherit) }
                guard let shelf = shelves.first(where: { $0.key == lowered }) else { return .stay }
                return take(shelf)
            }
        case .profiles(let browser):
            switch key {
            case .escape, .tab:
                return .cancelled
            case .delete:
                // Back to the browsers, unless there was only ever one.
                if shelves.count > 1 { stage = .browsers }
                return .stay
            case .enter:
                // Open in's ⏎ is Last used; a link or a route being composed
                // goes back to its card, as the list always did.
                return blank == .lastUsed ? .chose(.lastUsed(browser)) : .cancelled
            case .character(let typed):
                let lowered = Character(typed.lowercased())
                if lowered == "0", blank == .inherit { return .chose(.inherit) }
                guard let index = Self.profileKeys.firstIndex(of: lowered),
                      let shelf = shelves.first(where: { $0.browser == browser }),
                      shelf.profiles.indices.contains(index) else { return .stay }
                return .chose(.profile(shelf.profiles[index].key))
            }
        }
    }

    /// The card for the step in front.
    public func rendering(header: String) -> Rendering {
        switch stage {
        case .browsers:
            var items: [Item] = []
            if blank == .inherit {
                items.append(Item(key: "0", title: "Inherit", detail: inheritDetail ?? "follow the rules",
                                  selected: current == .inherit))
            }
            for (index, shelf) in shelves.enumerated() {
                let isDefault = shelf.bundleID == defaultBundleID || (defaultBundleID == nil && index == 0)
                var detail: String?
                if !shelf.isApp {
                    detail = shelf.profiles.count == 1 ? "1 profile" : "\(shelf.profiles.count) profiles"
                }
                if isDefault { detail = detail.map { "default · \($0)" } ?? "default" }
                let selected = shelf.isApp ? current == .app(shelf.bundleID) : chosenBrowser == shelf.browser
                items.append(Item(key: shelf.key.map(String.init) ?? "", title: shelf.name, detail: detail,
                                  selected: selected))
            }
            return Rendering(header: header, items: items,
                             footer: "⏎ \(shelves.first?.name ?? "")    esc back")
        case .profiles(let browser):
            var items: [Item] = []
            switch blank {
            case .lastUsed:
                items.append(Item(key: "⏎", title: "Last used", detail: nil, selected: false))
            case .inherit:
                items.append(Item(key: "0", title: "Inherit", detail: inheritDetail ?? "follow the rules",
                                  selected: current == .inherit))
            case .none:
                break
            }
            let shelf = shelves.first { $0.browser == browser }
            for (index, entry) in (shelf?.profiles ?? []).enumerated() where index < Self.profileKeys.count {
                items.append(Item(key: String(Self.profileKeys[index]), title: entry.profile.display,
                                  detail: nil, selected: current == .profile(entry.key)))
            }
            let back = shelves.count > 1 ? "⌫ browsers    " : ""
            return Rendering(header: browser.label, items: items, footer: "\(back)esc back")
        }
    }

    /// The browser of the current choice, to mark it on the first step.
    private var chosenBrowser: Browser? {
        guard case .profile(let key)? = current else { return nil }
        for shelf in shelves where shelf.profiles.contains(where: { $0.key == key }) {
            return shelf.browser
        }
        return nil
    }
}
