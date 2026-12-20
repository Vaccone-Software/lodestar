import AppKit
import LodestarConfig
import LodestarCore
import LodestarWindows

package struct StarMap {
    package struct App {
        package var target: GraphTarget
        package var icon: NSImage?

        package init(_ target: GraphTarget, icon: NSImage?) {
            self.target = target
            self.icon = icon
        }

        package var name: String {
            switch target {
            case let .app(name): Self.spoken(name)
            case let .browserProfile(profile): profile.display
            }
        }

        package var browser: String? {
            guard case let .browserProfile(profile) = target else { return nil }
            return profile.browser.label
        }

        private static let makers = ["Microsoft ", "Google ", "Adobe "]

        private static func spoken(_ name: String) -> String {
            makers.first { name.hasPrefix($0) && name.count > $0.count }.map { String(name.dropFirst($0.count)) } ?? name
        }
    }

    package var names: [String: String]
    package var apps: [String: [App]]
    package var trigger: Config.Trigger
    package var keep: Bool

    package init(names: [String: String], apps: [String: [App]] = [:], trigger: Config.Trigger = .rightCommand,
                 keep: Bool = true)
    {
        self.names = names
        self.apps = apps
        self.trigger = trigger
        self.keep = keep
    }

    static let places: [(gesture: String, key: String, name: String)] = [
        ("scroll", "`", "Scroll"), ("commands", "-", "Commands"), ("graph", "=", "Letters"), ("launcher", "space", "Launcher"),
        ("web-bar", "return", "Ask"), ("hints", ";", "Click"), ("breaths", "'", "Layouts"),
        ("settings", ",", "Settings"), ("draft", ".", "Speak"), ("select", "/", "Select"),
    ]

    package static func names(disabled: Set<String>, editor: Bool) -> [String: String] {
        var out: [String: String] = [:]
        for place in places where !disabled.contains(place.key) {
            out[place.key] = place.name
        }
        if editor {
            out["tab"] = "Editor"
        }
        return out
    }

    package static func windowPlaces(_ apps: [String], disabled: Set<String>) -> [String: String] {
        guard apps.count > 1 else { return [:] }
        var out: [String: String] = [:]
        for (index, app) in apps.prefix(9).enumerated() where !disabled.contains("\(index + 1)") {
            out["\(index + 1)"] = app
        }
        if !disabled.contains("0") {
            out["0"] = "Fill"
        }
        return out
    }
}

package final class StarMapView: Canvas {
    static let unit: CGFloat = 78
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
    private let changing: Bool
    private var letterFrames: [String: NSRect] = [:]
    package var onKey: ((String) -> Void)?

    package static var inset: CGFloat {
        margin
    }

    package static func isLetter(_ key: String) -> Bool {
        Gestures.graphLetters.contains(key)
    }

    package private(set) var drawn: [String: String] = [:]

    static func span(_ units: CGFloat, unit: CGFloat) -> CGFloat {
        (unit * units + gap * (units - 1)).rounded()
    }

    static func size(unit: CGFloat) -> NSSize {
        NSSize(width: span(units, unit: unit) + margin * 2,
               height: unit * CGFloat(rows.count) + rise * CGFloat(rows.count - 1) + margin * 2 + Grid.tight)
    }

    package init(_ map: StarMap, widest: CGFloat = .greatestFiniteMagnitude, largest: CGFloat = StarMapView.unit,
                 changing: Bool = false)
    {
        self.map = map
        self.changing = changing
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

    override package func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard changing, let hit = letterFrames.first(where: { $0.value.contains(point) }) else {
            super.mouseDown(with: event)
            return
        }
        onKey?(hit.key)
    }

    private func place(_ key: String, in box: NSRect) {
        let legend = Self.legends[key] ?? key
        let apps = map.apps[key] ?? []
        let name = changing ? nil : map.names[key]
        let changes = changing && Self.isLetter(key)
        if changes {
            letterFrames[key] = box
        }
        guard name != nil || !apps.isEmpty || changes else {
            sunk(legend, in: box)
            return
        }
        slab(box)
        let inset = Grid.close
        words(legend, in: NSRect(x: box.minX + inset, y: box.minY + Grid.half, width: box.width - inset, height: Self.text),
              role: .heading, color: BarTheme.secondaryColor)
        if let name {
            self.name(name, at: NSPoint(x: box.minX + inset, y: box.maxY - Self.text - Grid.close), room: Self.room(box.width),
                      role: .heading)
            drawn[key] = name
        }
        guard !apps.isEmpty else { return }
        wear(apps, in: box)
        drawn[key] = apps.map { [$0.browser, $0.name].compactMap(\.self).joined(separator: " ") }.joined(separator: ", ")
    }

    private static let worn: CGFloat = 28
    private static let lap: CGFloat = 0.42
    private static let line: CGFloat = 16

    static func room(_ unit: CGFloat) -> CGFloat {
        unit - Grid.close - Grid.hair
    }

    private func wear(_ apps: [StarMap.App], in box: NSRect) {
        let last = box.maxY - Self.text - Grid.close
        let side = min(Self.worn, last - Self.line - Grid.hair - box.minY - Grid.half)
        let icons = Array(apps.compactMap(\.icon).prefix(2))
        let step = (side * Self.lap).rounded()
        for (index, image) in icons.enumerated().reversed() {
            let x = box.maxX - Grid.half - side - CGFloat(icons.count - 1 - index) * step
            picture(image, in: NSRect(x: x, y: box.minY + Grid.half, width: side, height: side))
        }
        let room = Self.room(box.width)
        for (index, line) in Self.lines(apps, room: room).reversed().enumerated() {
            name(line.text, at: NSPoint(x: box.minX + Grid.close, y: last - CGFloat(index) * Self.line), room: room,
                 role: line.quiet ? .meta : .heading, color: line.quiet ? BarTheme.secondaryColor : BarTheme.ink)
        }
    }

    struct Line: Equatable {
        var text: String
        var quiet = false
    }

    static func lines(_ apps: [StarMap.App], room: CGFloat) -> [Line] {
        guard let first = apps.first else { return [] }
        if apps.count == 2 {
            return apps.map { Line(text: $0.name) }
        }
        if apps.count > 2 {
            return [Line(text: first.name), Line(text: "\(apps.count - 1) more", quiet: true)]
        }
        if let browser = first.browser {
            return [Line(text: browser, quiet: true), Line(text: first.name)]
        }
        let words = first.name.split(separator: " ")
        guard words.count > 1, BarTheme.width(of: first.name, in: .heading, night: true) > room else { return [Line(text: first.name)] }
        return [Line(text: String(words[0])), Line(text: words.dropFirst().joined(separator: " "))]
    }
}
