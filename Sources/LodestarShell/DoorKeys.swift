import AppKit
import LodestarCore
import LodestarWindows

package struct DoorKeys: Equatable {
    package enum Token: Equatable {
        case key(String)
        case any(String)
        case word(String)
    }

    package enum Part: Equatable {
        case heading(String)
        case step(Int, String)
        case row([Token], String, String?)
        case pair(String, String, String, String)
    }

    package let name: String
    package let glyph: Glyph
    package let parts: [Part]

    private static func row(_ keys: String, _ text: String, _ detail: String? = nil) -> Part {
        .row(keys.split(separator: " ").map(String.init).map { word in
            switch word {
            case "letter": .any(word)
            case "then", "to": .word(word)
            default: .key(word)
            }
        }, text, detail)
    }

    package static let click = DoorKeys(name: "Click", glyph: .click, parts: [
        row("letter", "Click"),
        row("⇧ letter", "Chain click", "Clicks, then puts up new letters so you can click again"),
        row("⌃ letter", "Right click"),
        row("⌘ letter", "Open in a new tab", "For links"),
        .heading("No letter on it?"),
        row("/", "Search", "Type a word you can see, then return"),
    ])

    package static let scroll = DoorKeys(name: "Scroll", glyph: .scroll, parts: [
        .heading("Hold to scroll"),
        .pair("j", "Down", "k", "Up"),
        .pair("h", "Left", "l", "Right"),
        row("⇧", "Faster", "Hold it with any of these"),
        .heading("Press to jump"),
        row("d", "Half a page down"),
        row("u", "Half a page up"),
        row("g then g", "Top of the page"),
        row("⇧ g", "Bottom of the page"),
        .pair("0", "Left edge", "$", "Right edge"),
        .heading("Scroll a different part"),
        row("/", "Choose where", "Type a word in the part you want, such as the sidebar"),
    ])

    package static let keep = DoorKeys(name: "Keep", glyph: .copied, parts: [
        .heading("Paste"),
        row("letter", "Paste", "Plain text"),
        row("⇧ letter", "Paste with formatting"),
        row("⌃ letter", "Paste converted", "A sum’s answer, a color’s name, a time in your time zone"),
        row("1 to 4", "Paste a keepsake"),
        .heading("Change a card"),
        row("⌘ letter", "Options", "Edit, keep, save, or delete"),
        .heading("Find something"),
        row("/", "Search"),
        row("⇥", "Only from one app"),
        row("=", "Bring", "Type a word from another window, and it pastes here"),
    ])

    package static let select = DoorKeys(name: "Select", glyph: .select, parts: [
        .step(1, "Type the first word you want"),
        row("⏎", "Start there"),
        .step(2, "Type the last word you want"),
        row("⏎", "Copy everything between"),
        .heading("It marked the wrong one"),
        row("⌥ letter", "Choose another match"),
        row("⌫", "Go back"),
        .heading("You only want one word"),
        row("⌘ c", "Copy the first word"),
    ])
}

package final class DoorKeysView: Canvas {
    static let width: CGFloat = 344
    private static let keys: CGFloat = 110
    private static let inset = Grid.section

    package init(_ door: DoorKeys) {
        super.init(size: NSSize(width: Self.width, height: 1))
        var y = Self.inset
        glyph(door.glyph, at: NSPoint(x: Self.inset, y: y))
        words(door.name, in: NSRect(x: Self.inset + 34, y: y - 2, width: 240, height: 24), role: .roomTitle)
        y += Grid.margin + Grid.tight
        for part in door.parts {
            y = place(part, at: y)
        }
        y = place(.row([.key("esc")], "Close", nil), at: y + Grid.part)
        setFrameSize(NSSize(width: Self.width, height: y + Grid.part))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(door.name) keys")
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    private var text: CGFloat {
        Self.inset + Self.keys
    }

    private func place(_ part: DoorKeys.Part, at y: CGFloat) -> CGFloat {
        switch part {
        case let .heading(title):
            let top = y + Grid.group
            words(title, in: NSRect(x: Self.inset, y: top, width: Self.width, height: 18), role: .heading,
                  color: BarTheme.secondaryColor)
            return top + 22
        case let .step(number, title):
            let top = y + Grid.part
            let ring = NSRect(x: Self.inset, y: top, width: 20, height: 20)
            outline(ring, radius: ring.height / 2)
            words("\(number)", in: ring, role: .heading, color: BarTheme.secondaryColor, align: .centre, centred: true)
            words(title, in: NSRect(x: ring.maxX + Grid.close, y: top, width: 270, height: 20), role: .label)
            return top + 24
        case let .row(tokens, title, detail):
            var x = Self.inset
            for token in tokens {
                switch token {
                case let .key(legend):
                    x += key(legend, at: NSPoint(x: x, y: y + 5)).width
                case let .any(word):
                    x += self.token(word, at: NSPoint(x: x, y: y + 5)).width
                case let .word(word):
                    let width = BarTheme.width(of: word, in: .meta)
                    words(word, in: NSRect(x: x, y: y + 5, width: width, height: KeySize.standard.faceHeight), role: .meta,
                          color: BarTheme.secondaryColor, centred: true)
                    x += width
                }
                x += Grid.tight + 1
            }
            let room = Self.width - text - Self.inset + Grid.close
            var bottom = y + 6 + words(title, in: NSRect(x: text, y: y + 6, width: room, height: 20), role: .label)
            if let detail {
                bottom += 1 + words(detail, in: NSRect(x: text, y: bottom + 1, width: room, height: 100), role: .meta,
                                    color: BarTheme.secondaryColor)
            }
            return max(bottom, y + 29) + Grid.tight
        case let .pair(first, firstName, second, secondName):
            for (index, half) in [(first, firstName), (second, secondName)].enumerated() {
                let x = Self.inset + CGFloat(index) * (Self.width - Self.inset * 2) / 2
                let width = key(half.0, at: NSPoint(x: x, y: y + 5)).width
                words(half.1, in: NSRect(x: x + width + Grid.close, y: y + 6, width: 120, height: 20), role: .label)
            }
            return y + 33
        }
    }
}

package final class DoorPanel {
    private let panel = Ceramic.makePanel(level: .statusBar, takesKeys: false)
    private let root = NSView()
    private var view: DoorKeysView?
    package private(set) var door: DoorKeys?

    package init() {
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius, takesPointer: false)
        Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
        panel.ignoresMouseEvents = true
    }

    package var isVisible: Bool {
        panel.isVisible
    }

    package func show(_ door: DoorKeys) {
        if self.door != door {
            view?.removeFromSuperview()
            let made = DoorKeysView(door)
            root.addSubview(made)
            view = made
            self.door = door
        }
        guard let view else { return }
        let visible = ActivePolicy.presentationFrame
        let size = view.frame.size
        panel.setPaneFrame(NSRect(x: visible.maxX - size.width - Grid.section, y: visible.maxY - size.height - Grid.section,
                                  width: size.width, height: size.height), display: true)
        view.setFrameOrigin(.zero)
        panel.orderFrontRegardless()
    }

    package func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }

    #if DEBUG
        var window: NSWindow {
            panel
        }
    #endif
}
