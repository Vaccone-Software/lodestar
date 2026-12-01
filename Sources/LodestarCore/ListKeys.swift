import AppKit

public enum ListKeys {
    public static func delta(for selector: Selector, letter: String?, control: Bool) -> Int? {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            return 1
        case #selector(NSResponder.moveUp(_:)):
            return -1
        case #selector(NSResponder.deleteToEndOfParagraph(_:)):
            return -1
        case Self.noop:
            guard control, letter?.lowercased() == "j" else { return nil }
            return 1
        default:
            return nil
        }
    }

    public static func letter(of event: NSEvent?) -> String? {
        guard let event, event.type == .keyDown || event.type == .keyUp else { return nil }
        return event.charactersIgnoringModifiers
    }

    static let noop = NSSelectorFromString("noop:")
}
