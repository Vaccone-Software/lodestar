import AppKit
import LodestarConfig
import LodestarCore
import LodestarWindows

package struct StarMap {
    package var names: [String: String]
    package var apps: [String: [NSImage]]
    package var trigger: Config.Trigger
    package var keep: Bool

    package init(names: [String: String], apps: [String: [NSImage]] = [:], trigger: Config.Trigger = .rightCommand,
                 keep: Bool = true)
    {
        self.names = names
        self.apps = apps
        self.trigger = trigger
        self.keep = keep
    }

    static let places: [(gesture: String, key: String, name: String)] = [
        ("scroll", "`", "Scroll"), ("commands", "-", "Menus"), ("launcher", "space", "Open anything"),
        ("web-bar", "return", "Ask"), ("hints", ";", "Click"), ("breaths", "'", "Layouts"),
        ("settings", ",", "Settings"), ("draft", ".", "Speak"), ("select", "/", "Select"),
    ]

    package static func names(disabled: Set<String>, editor: Bool) -> [String: String] {
        var out: [String: String] = [:]
        for place in places where !disabled.contains(place.key) {
            out[place.key] = place.name
        }
        if editor {
            out["tab"] = "Fix"
        }
        return out
    }
}

package final class StarMapView: Canvas {
    static let unit: CGFloat = 68
    static let gap: CGFloat = Grid.close
    static let rise: CGFloat = Grid.part
    static let margin: CGFloat = Grid.group + Grid.tight
    static let units: CGFloat = 14.5
    private static let command: CGFloat = 1.25
    private static let mark: CGFloat = 40
    private static let text: CGFloat = 18

    private enum Cap {
        case code(Int64, CGFloat)
        case label(String, CGFloat)
        case command(left: Bool)
        case arrows
    }

    private static let rows: [[Cap]] = [
        [50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24].map { .code($0, 1) } + [.label("delete", 1.5)],
        [.code(48, 1.5)] + [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, 42].map { .code($0, 1) },
        [.label("caps lock", 1.75)] + [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39].map { .code($0, 1) } + [.code(36, 1.75)],
        [.label("shift", 2.25)] + [6, 7, 8, 9, 11, 45, 46, 43, 47, 44].map { .code($0, 1) } + [.label("shift", 2.25)],
        [.label("fn", 1), .label("⌃", 1), .label("⌥", 1), .command(left: true), .code(49, 5), .command(left: false),
         .label("⌥", 1), .label("←", 1), .arrows, .label("→", 1)],
    ]

    private static let legends = ["tab": "⇥", "return": "⏎"]

    private let map: StarMap
    private let unit: CGFloat
    package private(set) var drawn: [String: String] = [:]

    static func span(_ units: CGFloat, unit: CGFloat) -> CGFloat {
        (unit * units + gap * (units - 1)).rounded()
    }

    static func size(unit: CGFloat) -> NSSize {
        NSSize(width: span(units, unit: unit) + margin * 2,
               height: unit * CGFloat(rows.count) + rise * CGFloat(rows.count - 1) + margin * 2 + Grid.tight)
    }

    package init(_ map: StarMap, widest: CGFloat = .greatestFiniteMagnitude, largest: CGFloat = StarMapView.unit) {
        self.map = map
        let room = (widest - Self.margin * 2 - Self.gap * (Self.units - 1)) / Self.units
        unit = min(largest, room.rounded(.down))
        super.init(size: Self.size(unit: unit))
        build()
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(drawn.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    private func build() {
        for (index, row) in Self.rows.enumerated() {
            var x = Self.margin
            let y = Self.margin + CGFloat(index) * (unit + Self.rise)
            for cap in row {
                switch cap {
                case let .code(code, units):
                    let box = NSRect(x: x, y: y, width: Self.span(units, unit: unit), height: unit)
                    place(Keys.names[code] ?? "", in: box)
                    x = box.maxX + Self.gap
                case let .label(text, units):
                    let box = NSRect(x: x, y: y, width: Self.span(units, unit: unit), height: unit)
                    sunk(text, in: box, low: true)
                    x = box.maxX + Self.gap
                case let .command(left):
                    let box = NSRect(x: x, y: y, width: Self.span(Self.command, unit: unit), height: unit)
                    if left == (map.trigger == .leftCommand) {
                        slab(box, pressed: true)
                        star(centre: NSPoint(x: box.midX, y: box.midY + Grid.tight), size: Self.mark)
                    } else {
                        sunk("⌘", in: box, low: true)
                    }
                    x = box.maxX + Self.gap
                case .arrows:
                    let half = (unit - Grid.tight) / 2
                    for (step, text) in ["↑", "↓"].enumerated() {
                        let box = NSRect(x: x, y: y + CGFloat(step) * (half + Grid.tight), width: unit, height: half)
                        well(box, radius: BarTheme.controlRadius)
                        words(text, in: box, role: .heading, color: BarTheme.secondaryColor, align: .centre, centred: true)
                    }
                    x += unit + Self.gap
                }
            }
        }
    }

    private func sunk(_ legend: String, in box: NSRect, low: Bool = false) {
        well(box)
        let line = NSRect(x: box.minX + Grid.close, y: low ? box.maxY - Self.text - Grid.close : box.minY + Grid.half,
                          width: box.width - Grid.close, height: Self.text)
        words(legend, in: line, role: .meta, color: BarTheme.secondaryColor)
    }

    private func place(_ key: String, in box: NSRect) {
        let legend = Self.legends[key] ?? key
        let apps = map.apps[key] ?? []
        let name = map.names[key]
        guard name != nil || !apps.isEmpty else {
            sunk(legend, in: box)
            return
        }
        slab(box)
        let inset = Grid.close
        words(legend, in: NSRect(x: box.minX + inset, y: box.minY + Grid.half, width: box.width - inset, height: Self.text),
              role: .heading, color: BarTheme.secondaryColor)
        if let name {
            words(name, in: NSRect(x: box.minX + inset, y: box.maxY - Self.text - Grid.close, width: box.width, height: Self.text), role: .heading)
            drawn[key] = name
        }
        guard !apps.isEmpty else { return }
        let side = unit / 2
        let shown = Array(apps.prefix(2))
        let step = side * 0.42
        for (index, image) in shown.enumerated().reversed() {
            let x = box.minX + inset - 1 + CGFloat(index) * step
            picture(image, in: NSRect(x: x, y: box.maxY - side - Grid.half, width: side, height: side))
        }
        drawn[key] = "app"
    }
}
