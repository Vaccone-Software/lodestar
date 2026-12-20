import Foundation
import LodestarCore

public struct InstalledBrowser: Equatable, Sendable {
    public let bundleID: String
    public let name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }

    public var browser: Browser? {
        Browser(bundleID: bundleID)
    }
}

public enum BrowserKeys {
    public static let order: [Character] = Array("asdfghjklqwertyuiopzxcvbnm")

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

public struct ProfilePicker: Equatable {
    public enum Blank: Equatable {
        case none
        case inherit
        case lastUsed
    }

    public enum Choice: Equatable {
        case profile(String)
        case inherit
        case lastUsed(Browser)
        case app(String)
    }

    public enum Stage: Equatable {
        case browsers
        case profiles(Browser)
    }

    public enum Key: Equatable {
        case character(Character)
        case enter
        case delete
        case escape
        case tab
    }

    public enum Outcome: Equatable {
        case stay
        case cancelled
        case chose(Choice)
    }

    public struct Shelf: Equatable {
        public let bundleID: String
        public let name: String
        public let browser: Browser?
        public let profiles: [(key: String, profile: BrowserProfile)]
        public let key: Character?

        public var isApp: Bool {
            browser == nil
        }

        public static func == (lhs: Shelf, rhs: Shelf) -> Bool {
            lhs.bundleID == rhs.bundleID && lhs.key == rhs.key && lhs.browser == rhs.browser
                && lhs.profiles.map(\.key) == rhs.profiles.map(\.key)
        }
    }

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

    public static let profileKeys: [Character] = Array("123456789abcdefghijklmnopqrstuvwxyz")

    public private(set) var stage: Stage
    public let shelves: [Shelf]
    public let blank: Blank
    public let defaultBundleID: String?
    public let current: Choice?
    public let inheritDetail: String?

    public init(profiles: [String: BrowserProfile], apps: [InstalledBrowser] = [],
                unreadable: Set<Browser> = [], defaultBundleID: String?,
                keys: [String: Character] = [:], blank: Blank, current: Choice? = nil,
                inheritDetail: String? = nil)
    {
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
            where !profileShelves.contains(app.bundleID) && !shelves.contains(where: { $0.bundleID == app.bundleID })
        {
            shelves.append(Shelf(bundleID: app.bundleID, name: app.browser?.label ?? app.name,
                                 browser: nil, profiles: [], key: nil))
        }
        if let defaultBundleID, let index = shelves.firstIndex(where: { $0.bundleID == defaultBundleID }) {
            shelves.insert(shelves.remove(at: index), at: 0)
        }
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
        if self.shelves.count == 1, let only = self.shelves.first?.browser {
            stage = .profiles(only)
        } else {
            stage = .browsers
        }
    }

    public var isEmpty: Bool {
        shelves.isEmpty
    }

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
            case let .character(typed):
                let lowered = Character(typed.lowercased())
                if lowered == "0", blank == .inherit {
                    return .chose(.inherit)
                }
                guard let shelf = shelves.first(where: { $0.key == lowered }) else { return .stay }
                return take(shelf)
            }
        case let .profiles(browser):
            switch key {
            case .escape, .tab:
                return .cancelled
            case .delete:
                if shelves.count > 1 {
                    stage = .browsers
                }
                return .stay
            case .enter:
                return blank == .lastUsed ? .chose(.lastUsed(browser)) : .cancelled
            case let .character(typed):
                let lowered = Character(typed.lowercased())
                if lowered == "0", blank == .inherit {
                    return .chose(.inherit)
                }
                guard let index = Self.profileKeys.firstIndex(of: lowered),
                      let shelf = shelves.first(where: { $0.browser == browser }),
                      shelf.profiles.indices.contains(index) else { return .stay }
                return .chose(.profile(shelf.profiles[index].key))
            }
        }
    }

    public func rendering(header: String) -> Rendering {
        switch stage {
        case .browsers:
            var items: [Item] = []
            if blank == .inherit {
                items.append(Item(key: "0", title: "Automatic", detail: inheritDetail ?? "follow the rules",
                                  selected: current == .inherit))
            }
            for (index, shelf) in shelves.enumerated() {
                let isDefault = shelf.bundleID == defaultBundleID || (defaultBundleID == nil && index == 0)
                var detail: String?
                if !shelf.isApp {
                    detail = shelf.profiles.count == 1 ? "1 profile" : "\(shelf.profiles.count) profiles"
                }
                if isDefault {
                    detail = detail.map { "default · \($0)" } ?? "default"
                }
                let selected = shelf.isApp ? current == .app(shelf.bundleID) : chosenBrowser == shelf.browser
                items.append(Item(key: shelf.key.map(String.init) ?? "", title: shelf.name, detail: detail,
                                  selected: selected))
            }
            return Rendering(header: header, items: items,
                             footer: "⏎ \(shelves.first?.name ?? "")    esc back")
        case let .profiles(browser):
            var items: [Item] = []
            switch blank {
            case .lastUsed:
                items.append(Item(key: "⏎", title: "Last used", detail: nil, selected: false))
            case .inherit:
                items.append(Item(key: "0", title: "Automatic", detail: inheritDetail ?? "follow the rules",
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

    private var chosenBrowser: Browser? {
        guard case let .profile(key)? = current else { return nil }
        for shelf in shelves where shelf.profiles.contains(where: { $0.key == key }) {
            return shelf.browser
        }
        return nil
    }
}
