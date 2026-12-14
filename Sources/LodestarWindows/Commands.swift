import Foundation

public enum Commands {
    public struct Row {
        public enum Verb {
            case menu(MenuItems.Item)
        }

        public let verb: Verb
        public let title: String
        public let crumb: String
        public let shortcut: String?
        public let source: String
        public let searchKey: String
    }

    public static func rows(menus: [MenuItems.Item], app: String) -> [Row] {
        menus.map { item in
            Row(verb: .menu(item),
                title: item.path.last ?? "",
                crumb: item.path.dropLast().joined(separator: " › "),
                shortcut: item.shortcut,
                source: app,
                searchKey: item.path.joined(separator: " "))
        }
    }

    public static func mixedSources(_ rows: [Row]) -> Bool {
        guard let first = rows.first?.source else { return false }
        return rows.contains { $0.source != first }
    }
}
