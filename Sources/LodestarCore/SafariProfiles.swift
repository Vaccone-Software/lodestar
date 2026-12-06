import Foundation

public enum SafariProfiles {
    public static let addressFieldID = "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD"
    public static let newTabMenuID = "NewTab"
    public static let tabButtonSubrole = "AXTabButton"

    static let titleSeparator = " — "

    public struct MenuProfile: Equatable, Sendable, Codable {
        public let name: String
        public let identifier: String
        public let isDefault: Bool

        public init(name: String, identifier: String, isDefault: Bool) {
            self.name = name
            self.identifier = identifier
            self.isDefault = isDefault
        }
    }

    public static func menuProfile(fromIdentifier identifier: String) -> MenuProfile? {
        let marker = "Window?isDefaultProfile="
        guard identifier.hasPrefix("New"), let range = identifier.range(of: marker) else { return nil }
        let raw = String(identifier[identifier.index(identifier.startIndex, offsetBy: 3) ..< range.lowerBound])
        let name = raw.removingPercentEncoding ?? raw
        guard !name.isEmpty else { return nil }
        let flag = identifier[range.upperBound...].prefix { $0 != "&" }
        return MenuProfile(name: name, identifier: identifier, isDefault: flag == "true")
    }

    public static func menuProfiles(fromIdentifiers identifiers: [String]) -> [MenuProfile] {
        var seen = Set<String>()
        return identifiers.compactMap(menuProfile(fromIdentifier:)).filter { seen.insert($0.name.lowercased()).inserted }
    }

    public static func profile(ofTitle title: String, among names: [String]) -> String? {
        let lowered = title.lowercased()
        return names
            .filter { lowered.hasPrefix($0.lowercased() + titleSeparator) }
            .max { $0.count < $1.count }
    }

    public static func isActiveTab(identifier: String?) -> Bool {
        identifier?.contains("isActive=true") ?? false
    }

    public static func mayType(_ url: String) -> Bool {
        let unwanted = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        let bare = String(String.UnicodeScalarView(url.unicodeScalars.filter { !unwanted.contains($0) }))
        return !bare.lowercased().hasPrefix("javascript:")
    }
}
