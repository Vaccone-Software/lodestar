import AppKit
import ObjectiveC

package extension BarTheme {
    enum Role: String, CaseIterable {
        case field
        case voice
        case title
        case roomTitle
        case body
        case quietVoice
        case typed
        case emphasis
        case figure
        case largeFigure
        case meta
        case name
        case label
        case control
        case heading
        case key
        case draft
        case draftMarked

        package var size: CGFloat {
            switch self {
            case .field, .largeFigure: Scale.input
            case .voice, .title, .roomTitle, .figure: Scale.title
            case .body, .quietVoice, .typed, .emphasis, .label, .control, .draft, .draftMarked: Scale.body
            case .meta, .name, .heading, .key: Scale.meta
            }
        }

        var weight: NSFont.Weight {
            switch self {
            case .field, .voice, .title, .body, .quietVoice, .control, .meta, .draft: .regular
            case .name, .label: .medium
            case .roomTitle, .typed, .emphasis, .figure, .largeFigure, .heading, .key, .draftMarked: .semibold
            }
        }

        var isFigure: Bool {
            self == .figure || self == .largeFigure
        }

        var isMono: Bool {
            self == .draft || self == .draftMarked
        }

        static func heavier(_ weight: NSFont.Weight) -> NSFont.Weight {
            switch weight {
            case .regular: .medium
            case .medium: .semibold
            case .semibold: .bold
            default: weight
            }
        }

        func weight(night: Bool) -> NSFont.Weight {
            night ? Self.heavier(weight) : weight
        }

        package func font(night: Bool, tabular: Bool = false) -> NSFont {
            let weight = weight(night: night)
            if isMono {
                return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
            }
            return tabular || isFigure
                ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                : NSFont.systemFont(ofSize: size, weight: weight)
        }

        static let narrowing: [NSFont.Width] = [.standard, NSFont.Width(rawValue: -0.1), .condensed]

        func font(night: Bool, width: NSFont.Width) -> NSFont {
            NSFont.systemFont(ofSize: size, weight: weight(night: night), width: width)
        }

        package func font(in appearance: NSAppearance, tabular: Bool = false) -> NSFont {
            font(night: BarTheme.isNight(appearance), tabular: tabular)
        }

        package var font: NSFont {
            font(night: Tone.systemDark)
        }

        var tabularFont: NSFont {
            font(night: Tone.systemDark, tabular: true)
        }
    }

    enum Display: CaseIterable {
        case say

        var size: CGFloat {
            58
        }

        package func font(night: Bool) -> NSFont {
            let plain = NSFont.systemFont(ofSize: size, weight: night ? .semibold : .medium)
            return plain.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
        }
    }

    internal static func spokenFont(size: CGFloat, strong: Bool, night: Bool) -> NSFont {
        let weight: NSFont.Weight = strong ? .semibold : .regular
        return NSFont.systemFont(ofSize: size, weight: night ? Role.heavier(weight) : weight)
    }

    internal static func isNight(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    struct Style: Hashable {
        package let role: Role
        let tabular: Bool
        package func font(in appearance: NSAppearance) -> NSFont {
            role.font(in: appearance, tabular: tabular)
        }
    }

    static func attributes(_ role: Role, tabular: Bool = false, color: NSColor? = nil,
                           in appearance: NSAppearance? = nil) -> [NSAttributedString.Key: Any]
    {
        let night = appearance.map(isNight) ?? Tone.systemDark
        var out: [NSAttributedString.Key: Any] = [
            .font: role.font(night: night, tabular: tabular),
            .lodestarStyle: Style(role: role, tabular: tabular),
        ]
        if let color {
            out[.foregroundColor] = color
        }
        return out
    }

    static func width(of text: String, in role: Role, tabular: Bool = false, night: Bool = Tone.systemDark) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: role.font(night: night, tabular: tabular)]).width)
    }

    static func spaceWidth(in role: Role) -> CGFloat {
        (" " as NSString).size(withAttributes: [.font: role.font]).width
    }
}

extension NSAttributedString.Key {
    static let lodestarStyle = NSAttributedString.Key("LodestarTypeStyle")
}

package protocol TypeBearing: NSView {
    var font: NSFont? { get set }
    func restyleAttributedText(_ restyle: (NSAttributedString) -> NSAttributedString?)
}

extension NSControl: TypeBearing {
    package func restyleAttributedText(_ restyle: (NSAttributedString) -> NSAttributedString?) {
        if let text = restyle(attributedStringValue) {
            attributedStringValue = text
        }
        if let field = self as? NSTextField,
           let placeholder = field.placeholderAttributedString, let text = restyle(placeholder)
        {
            field.placeholderAttributedString = text
        }
        if let button = self as? NSButton, let text = restyle(button.attributedTitle) {
            button.attributedTitle = text
        }
        for item in menu?.items ?? [] {
            if let title = item.attributedTitle, let text = restyle(title) {
                item.attributedTitle = text
            }
        }
    }
}

extension NSTextView: TypeBearing {
    package func restyleAttributedText(_ restyle: (NSAttributedString) -> NSAttributedString?) {
        guard let storage = textStorage, storage.length > 0, let text = restyle(storage) else { return }
        storage.setAttributedString(text)
    }
}

private final class TypeFollow {
    var style: BarTheme.Style?
    var observation: NSKeyValueObservation?
}

private var typeFollowKey = 0

package extension TypeBearing {
    private var follow: TypeFollow {
        if let existing = objc_getAssociatedObject(self, &typeFollowKey) as? TypeFollow {
            return existing
        }
        let made = TypeFollow()
        objc_setAssociatedObject(self, &typeFollowKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    var typeStyle: BarTheme.Style? {
        follow.style
    }

    func setRole(_ role: BarTheme.Role, tabular: Bool = false) {
        follow.style = BarTheme.Style(role: role, tabular: tabular)
        followLook()
        applyLook()
    }

    func followLook() {
        let follow = follow
        guard follow.observation == nil else { return }
        follow.observation = (self as NSView).observe(\.effectiveAppearance, options: []) { [weak self] _, _ in
            self?.applyLook()
        }
    }

    internal func applyLook() {
        let appearance = effectiveAppearance
        if let style = follow.style {
            let font = style.font(in: appearance)
            if self.font != font {
                self.font = font
            }
        }
        restyleAttributedText { text in
            var changed = false
            let out = NSMutableAttributedString(attributedString: text)
            text.enumerateAttribute(.lodestarStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                guard let style = value as? BarTheme.Style else { return }
                let font = style.font(in: appearance)
                if (text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont) != font {
                    out.addAttribute(.font, value: font, range: range)
                    changed = true
                }
            }
            return changed ? out : nil
        }
    }
}
