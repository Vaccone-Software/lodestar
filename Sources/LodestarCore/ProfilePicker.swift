import Foundation

/// Choosing a profile in two steps: the browser, then one of its profiles.
///
/// One flat list ran out of keys at nine, and a Mac with Brave, Safari and
/// Firefox has more profiles than that; past nine they could not be reached
/// at all. Split by browser, each list is short, and both steps are keys the
/// hand keeps: a browser's letter is the same on every Mac (b Brave, c
/// Chrome, e Edge, f Firefox, s Safari), and a profile's key is its place in
/// its browser's own list. The default browser comes first and takes ⏎.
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

    /// One browser and its profiles, the default browser first.
    public struct Shelf: Equatable {
        public let browser: Browser
        /// Canonical reference → profile, in the list's order.
        public let profiles: [(key: String, profile: BrowserProfile)]

        public static func == (lhs: Shelf, rhs: Shelf) -> Bool {
            lhs.browser == rhs.browser && lhs.profiles.map(\.key) == rhs.profiles.map(\.key)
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

    /// The browser's own key, the same on every Mac.
    public static func key(of browser: Browser) -> Character {
        switch browser {
        case .brave: return "b"
        case .chrome: return "c"
        case .edge: return "e"
        case .firefox: return "f"
        case .safari: return "s"
        }
    }

    public private(set) var stage: Stage
    public let shelves: [Shelf]
    public let blank: Blank
    /// The default browser, which ⏎ takes on the first step.
    public let defaultBrowser: Browser?
    /// What is chosen now, to mark it in the lists.
    public let current: Choice?
    /// What Inherit resolves to today.
    public let inheritDetail: String?

    /// Every browser with at least one profile, the default first, then in
    /// a fixed order; each browser's profiles by name.
    public init(profiles: [String: BrowserProfile], defaultBrowser: Browser?,
                blank: Blank, current: Choice? = nil, inheritDetail: String? = nil) {
        var shelves: [Shelf] = []
        for browser in Browser.allCases {
            let listed = profiles
                .filter { $0.value.browser == browser }
                .sorted { ($0.value.display.lowercased(), $0.key) < ($1.value.display.lowercased(), $1.key) }
                .map { (key: $0.key, profile: $0.value) }
            guard !listed.isEmpty else { continue }
            shelves.append(Shelf(browser: browser, profiles: listed))
        }
        if let defaultBrowser, let index = shelves.firstIndex(where: { $0.browser == defaultBrowser }) {
            shelves.insert(shelves.remove(at: index), at: 0)
        }
        self.shelves = shelves
        self.blank = blank
        self.defaultBrowser = defaultBrowser
        self.current = current
        self.inheritDetail = inheritDetail
        // With one browser there is nothing to choose between: its
        // profiles are the first thing shown.
        stage = shelves.count == 1 ? .profiles(shelves[0].browser) : .browsers
    }

    public var isEmpty: Bool { shelves.isEmpty }

    /// The browser ⏎ takes on the first step.
    private var enterBrowser: Browser? {
        shelves.first.map(\.browser)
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
                if let browser = enterBrowser { stage = .profiles(browser) }
                return .stay
            case .character(let typed):
                let lowered = Character(typed.lowercased())
                if lowered == "0", blank == .inherit { return .chose(.inherit) }
                guard let shelf = shelves.first(where: { Self.key(of: $0.browser) == lowered }) else {
                    return .stay
                }
                stage = .profiles(shelf.browser)
                return .stay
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
                let count = shelf.profiles.count == 1 ? "1 profile" : "\(shelf.profiles.count) profiles"
                let isDefault = shelf.browser == defaultBrowser || (defaultBrowser == nil && index == 0)
                items.append(Item(key: String(Self.key(of: shelf.browser)), title: shelf.browser.label,
                                  detail: isDefault ? "default · \(count)" : count,
                                  selected: chosenBrowser == shelf.browser))
            }
            return Rendering(header: header, items: items, footer: "⏎ \(enterBrowser?.label ?? "")    esc back")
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
