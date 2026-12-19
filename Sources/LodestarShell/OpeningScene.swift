import AppKit
import LodestarConfig
import LodestarCore

package final class OpeningScene: Canvas {
    static let whole = NSSize(width: 1470, height: 956)
    private static let picture = NSRect(x: 690, y: 226, width: 676, height: 476)
    private static let left: CGFloat = 104

    private let map: StarMap
    private let offered: StarMap
    private let spellsWell: Bool

    package init(map: StarMap, offered: StarMap, editor: Bool) {
        self.map = map
        self.offered = offered
        spellsWell = !editor
        super.init(size: Self.whole)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    private var run: OpeningRun!

    package func show(_ run: OpeningRun) {
        self.run = run
        clear()
        let scene = run.scene
        setAccessibilityLabel([scene.say, scene.sub].filter { !$0.isEmpty }.joined(separator: ". "))
        furniture()
        switch scene.picture {
        case .keyboard: greet()
        case .map: wide()
        default: column()
        }
        draw(scene.picture)
    }

    private func furniture() {
        if let door = run.opening.door {
            glyph(door.glyph, at: NSPoint(x: Self.left, y: 56), size: 22)
            words(door.name, in: NSRect(x: Self.left + 36, y: 56, width: 200, height: 24), role: .roomTitle)
        }
        let out = Self.whole.width - Self.left - 80
        let width = key("esc", at: NSPoint(x: out, y: 56)).width
        words("Skip", in: NSRect(x: out + width + Grid.close, y: 56, width: 60, height: 20), role: .body,
              color: BarTheme.secondaryColor)
        for index in run.scenes.indices {
            let dot = NSRect(x: Self.left + CGFloat(index) * 16, y: 884, width: 8, height: 8)
            fill(dot, index == run.index ? BarTheme.ink : BarTheme.wellEdge, radius: dot.height / 2)
        }
    }

    private func wide(_ text: String, _ role: BarTheme.Role) -> CGFloat {
        BarTheme.width(of: text, in: role, night: BarTheme.isNight(effectiveAppearance))
    }

    private func greet() {
        let middle = NSRect(x: 0, y: 62, width: Self.whole.width, height: 100)
        let height = say(run.scene.say, in: middle, as: .greet, align: .centre)
        words(run.scene.sub, in: NSRect(x: 0, y: 62 + height + Grid.part, width: Self.whole.width, height: 40), role: .field,
              color: BarTheme.secondaryColor, align: .centre)
    }

    private func wide() {
        let height = say(run.scene.say, in: NSRect(x: 124, y: 100, width: 1200, height: 80))
        caps(at: NSPoint(x: 124, y: 100 + height + Grid.section))
    }

    private func column() {
        let width: CGFloat = 530
        let probe = Canvas(size: Self.whole)
        probe.appearance = effectiveAppearance
        let room = NSRect(x: 0, y: 0, width: width, height: 600)
        let say = probe.say(run.scene.say, in: room)
        let sub = run.scene.sub.isEmpty ? 0 : probe.words(run.scene.sub, in: room.insetBy(dx: 20, dy: 0), role: .field)
        let gap: CGFloat = 26
        let total = say + (sub > 0 ? gap + sub : 0) + gap + Grid.close + KeySize.stage.height
        var y = ((Self.whole.height - 30 - total) / 2).rounded()
        y += self.say(run.scene.say, in: NSRect(x: Self.left, y: y, width: width, height: say)) + gap
        if sub > 0 {
            y += words(run.scene.sub, in: NSRect(x: Self.left, y: y, width: width - 40, height: sub), role: .field,
                       color: BarTheme.secondaryColor) + gap
        }
        caps(at: NSPoint(x: Self.left, y: y + Grid.close))
    }

    private func caps(at start: NSPoint) {
        var x = start.x
        let face = NSRect(x: 0, y: start.y, width: 300, height: KeySize.stage.faceHeight)
        func lit(_ step: Int?) -> Bool {
            step == run.step && !run.done
        }
        func say(_ text: String, _ role: BarTheme.Role, _ color: NSColor) {
            let width = wide(text, role) + 2
            words(text, in: NSRect(x: x, y: face.minY, width: width, height: face.height), role: role, color: color,
                  centred: true)
            x += width + Grid.part
        }
        for cap in run.scene.caps {
            switch cap {
            case .star:
                x += key(KeyLegend.star, at: NSPoint(x: x, y: start.y), size: .stage, pressed: run.starDown).width + 10
            case let .key(legend, step):
                let moving = (legend == "j" && run.moving > 0) || (legend == "k" && run.moving < 0)
                x += key(legend, at: NSPoint(x: x, y: start.y), size: .stage, lit: lit(step), pressed: moving).width + 10
            case let .typed(word, step):
                x += key(word, at: NSPoint(x: x, y: start.y), size: .stage, lit: lit(step)).width + 10
            case let .word(text): say(text, .roomTitle, BarTheme.ink)
            case .then: say("then", .title, BarTheme.secondaryColor)
            case .gap: x += Grid.part
            }
        }
    }

    private func draw(_ picture: Opening.Picture) {
        let step = run.step
        switch picture {
        case .keyboard: keyboard()
        case .windows: desk(front: run.done ? "Mail" : "Notes")
        case .speak:
            desk(front: "Mail")
            mail(said: step == 2)
            if step == 1 {
                draft()
            }
        case .fix:
            desk(front: "Mail")
            mail(said: true, marked: step == 1, fixed: step == 2)
        case .paste:
            desk(front: "Mail")
            mail(said: true, fixed: true, address: step == 2)
            if step == 1 {
                shelf(chosen: 0, at: NSPoint(x: Self.picture.minX, y: 566), lit: true)
            }
        case .hints:
            desk(front: step == 2 ? "Notes" : "Mail")
            if step < 2 {
                mail(said: true, fixed: true, address: true, hinted: step == 1)
            }
        case .map:
            if run.mapUp {
                board(run.scene.waits ? offered : map)
            } else {
                star(centre: NSPoint(x: Self.whole.width / 2, y: 560), size: 300)
            }
        case .inbox: inbox(lit: step == 0 ? "f" : nil, chosen: step == 1 ? 0 : nil)
        case .menu:
            inbox(lit: step == 0 ? "s" : nil, rows: step == 2 ? 2 : 4)
            if step == 1 {
                menu()
            }
        case .search:
            inbox(lit: step == 0 ? "" : nil, chosen: step == 3 ? 1 : nil, found: step == 1 || step == 2 ? run.typed : "")
            if step == 1 || step == 2 {
                bar(.click, run.typed, app: "Mail")
            }
        case .page, .jumps: page(aimed: false)
        case .aim:
            page(aimed: step == 3)
            if step == 1 || step == 2 {
                bar(.scroll, run.typed, app: "Safari")
            }
        case .cards:
            note(run.done ? ["We are at 14 Harbor Street."] : ["We are at"])
            if !run.done {
                shelf(chosen: 0, at: NSPoint(x: 690, y: 450), lit: true)
            }
        case .options:
            note(["We are at 14 Harbor Street."])
            shelf(chosen: 1, at: NSPoint(x: 690, y: 450), lit: true)
            if run.done {
                options()
            }
        case .bring: bring()
        case .firstWord, .lastWord: story()
        case .panel:
            if let door = run.opening.door {
                let view = DoorKeysView(door)
                let origin = NSPoint(x: Self.picture.midX - view.frame.width / 2, y: (940 - view.frame.height) / 2)
                slab(NSRect(origin: origin, size: view.frame.size), .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.stage)
                view.setFrameOrigin(origin)
                addSubview(view)
            }
        }
    }

    private func keyboard() {
        let unit: CGFloat = 84, gap: CGFloat = 9
        func span(_ units: CGFloat) -> CGFloat {
            (unit * units + gap * (units - 1)).rounded()
        }
        let rows: [[(String, CGFloat)]] = [
            [("tab", 1.5)] + "qwertyuiop[]\\".map { (String($0), 1) },
            [("caps lock", 1.75)] + "asdfghjkl;'".map { (String($0), 1) } + [("return", 1.75)],
            [("shift", 2.25)] + "zxcvbnm,./".map { (String($0), 1) } + [("shift", 2.25)],
            [("fn", 1), ("control", 1), ("option", 1), ("command", 1.25), ("", 5), ("command", 1.25), ("option", 1),
             ("←", 1), ("arrows", 1), ("→", 1)],
        ]
        let start = ((Self.whole.width - span(14.5)) / 2).rounded()
        let pressed = run.starDown || run.done
        for (index, row) in rows.enumerated() {
            var x = start
            let y = 330 + CGFloat(index) * (unit + gap)
            for (place, (legend, units)) in row.enumerated() {
                let box = NSRect(x: x, y: y, width: span(units), height: unit)
                x = box.maxX + gap
                if index == 3, place == (map.trigger == .leftCommand ? 3 : 5) {
                    let lifted = box.offsetBy(dx: 0, dy: -Grid.tight)
                    slab(lifted, .star, side: Grid.close, pressed: pressed)
                    let drop: CGFloat = pressed ? 7 : 0
                    star(centre: NSPoint(x: lifted.midX, y: lifted.midY - Grid.close + drop), size: 50, onSlab: true)
                    let low = NSRect(x: lifted.minX, y: lifted.maxY - 25 + drop, width: lifted.width, height: 18)
                    words("command", in: low, role: .meta, color: BarTheme.slabQuiet, align: .centre)
                } else if legend == "arrows" {
                    let half = NSRect(x: box.minX, y: box.minY, width: box.width, height: (unit - Grid.half) / 2)
                    for (text, part) in [("↑", half), ("↓", half.offsetBy(dx: 0, dy: half.height + Grid.half))] {
                        well(part, radius: BarTheme.controlRadius)
                        words(text, in: part, role: .body, color: BarTheme.secondaryColor, align: .centre, centred: true)
                    }
                } else {
                    well(box)
                    if legend.count == 1 {
                        words(legend, in: box, role: .title, color: BarTheme.secondaryColor, align: .centre, centred: true)
                    } else {
                        words(legend, in: NSRect(x: box.minX + Grid.part, y: box.maxY - 27, width: box.width - Grid.section,
                                                 height: 18), role: .meta, color: BarTheme.secondaryColor,
                              align: place == row.count - 1 ? .right : .left)
                    }
                }
            }
        }
        let pad = NSRect(x: (Self.whole.width - 520) / 2 - 52, y: 330 + 4 * (unit + gap) + Grid.part, width: 520, height: 340)
        outline(pad, radius: BarTheme.surfaceRadius)
    }

    private func sheet(_ rect: NSRect) {
        slab(rect, .key, radius: BarTheme.surfaceRadius, side: Ceramic.Side.stage)
    }

    private func desk(front: String) {
        let behind = ["Notes", "Safari", "Mail"].filter { $0 != front }
        for (index, name) in behind.enumerated() {
            let shift = CGFloat(behind.count - index)
            let rect = NSRect(x: 690 + 22 * shift, y: 226 - 34 * shift, width: 676, height: 476)
            slab(rect, .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.stage)
            words(name, in: NSRect(x: rect.minX + 34, y: rect.minY + Grid.close, width: 200, height: 20), role: .emphasis,
                  color: BarTheme.secondaryColor)
        }
        if front == "Mail" {
            mail()
        } else {
            sheet(Self.picture)
            words("Things to bring", in: NSRect(x: 726, y: 256, width: 500, height: 30), role: .largeFigure)
            lines(6, in: NSRect(x: 726, y: 320, width: 560, height: 300))
        }
    }

    private func lines(_ count: Int, in rect: NSRect, on canvas: Canvas? = nil) {
        let widths: [CGFloat] = [0.96, 0.88, 1, 0.74, 0.92, 0.6]
        for index in 0 ..< count {
            let line = NSRect(x: rect.minX, y: rect.minY + CGFloat(index) * 23, width: rect.width * widths[index % 6], height: 9)
            (canvas ?? self).fill(line, BarTheme.wellEdge, radius: line.height / 2)
        }
    }

    private struct Bit {
        var text: String
        var wash = false
        var line: NSColor?
    }

    @discardableResult
    private func bits(_ bits: [Bit], at point: NSPoint, role: BarTheme.Role = .title) -> [NSRect] {
        var x = point.x
        let font = role.font(in: effectiveAppearance)
        let height = ceil(font.ascender - font.descender)
        return bits.map { bit in
            let width = wide(bit.text, role)
            let rect = NSRect(x: x, y: point.y, width: width, height: height)
            if bit.wash {
                fill(rect.insetBy(dx: 0, dy: -3), BarTheme.litWash)
            }
            words(bit.text, in: NSRect(x: x, y: point.y, width: width + 4, height: height), role: role)
            if let line = bit.line {
                fill(NSRect(x: x, y: rect.maxY + 1, width: width, height: KeyMark.underline), line)
            }
            x += width
            return rect
        }
    }

    private func caret(after rect: NSRect) {
        fill(NSRect(x: rect.maxX + 2, y: rect.minY - 1, width: 2, height: rect.height + 2), BarTheme.accent)
    }

    private func mail(said: Bool = false, marked: Bool = false, fixed: Bool = false, address: Bool = false, hinted: Bool = false) {
        let box = Self.picture
        sheet(box)
        let x = box.minX + 36
        words("Dinner on Friday", in: NSRect(x: x, y: 256, width: 400, height: 30), role: .largeFigure)
        words("To Ana Moreno", in: NSRect(x: x, y: 288, width: 400, height: 22), role: .body, color: BarTheme.secondaryColor)
        let send = NSRect(x: box.maxX - 36 - 78, y: 256, width: 78, height: 38)
        slab(send, .star, radius: BarTheme.controlRadius, side: Ceramic.Side.row)
        words("Send", in: send, role: .emphasis, color: BarTheme.slabInk, align: .centre, centred: true)
        fill(NSRect(x: x, y: 328, width: box.width - 72, height: 1), BarTheme.hairline)
        let word = fixed || spellsWell ? "really" : "realy"
        let first = bits([Bit(text: "Hi Ana, I’m "), Bit(text: word, line: marked ? BarTheme.accent : nil),
                          Bit(text: " glad you can come.")], at: NSPoint(x: x, y: 354))
        var last = first[2]
        if said {
            last = bits([Bit(text: "Dinner is at eight, and the table is under my name.")], at: NSPoint(x: x, y: 388))[0]
        }
        if address {
            last = bits([Bit(text: "14 Harbor Street")], at: NSPoint(x: x, y: 422))[0]
        }
        if !marked, !hinted {
            caret(after: last)
        }
        if marked {
            key("j", at: NSPoint(x: first[1].midX - 12, y: first[1].minY - 27), lit: false)
        }
        if hinted {
            key("F", at: NSPoint(x: send.minX - 14, y: send.minY - 12), lit: true)
            key("D", at: NSPoint(x: 740, y: 164))
            key("S", at: NSPoint(x: 718, y: 198))
        }
    }

    private func draft() {
        let box = NSRect(x: 756, y: 560, width: 544, height: 118)
        slab(box, .pane, radius: BarTheme.surfaceRadius, side: 0)
        let x = box.minX + 26
        let text = "Dinner is at eight, and the table"
        words(text, in: NSRect(x: x, y: box.minY + 22, width: 500, height: 24), role: .title)
        words("is under my name.", in: NSRect(x: x + wide(text + " ", .title), y: box.minY + 22, width: 220, height: 24),
              role: .title, color: BarTheme.secondaryColor)
        app("Mail", in: NSRect(x: x, y: box.minY + 68, width: 24, height: 24))
        words("Mail", in: NSRect(x: x + 34, y: box.minY + 70, width: 100, height: 20), role: .body)
        key("⏎", at: NSPoint(x: box.maxX - 60, y: box.minY + 68), lit: true)
    }

    private static let homes = ["Mail": "/System/Applications/Mail.app", "Maps": "/System/Applications/Maps.app",
                                "Notes": "/System/Applications/Notes.app", "Safari": "/Applications/Safari.app"]

    private func app(_ name: String, in rect: NSRect) {
        guard let path = Self.homes[name] else { return }
        picture(NSWorkspace.shared.icon(forFile: path), in: rect)
    }

    private func card(_ legend: String, _ text: String, _ from: String, in box: NSRect, chosen: Bool, lit: Bool) {
        slab(box, chosen ? .star : .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.large)
        key(legend, at: NSPoint(x: box.minX + 18, y: box.minY + 18), lit: lit)
        words(text, in: NSRect(x: box.minX + 18, y: box.minY + 54, width: box.width - 34, height: 80), role: .label,
              color: chosen ? BarTheme.slabInk : BarTheme.ink)
        words(from, in: NSRect(x: box.minX + 18, y: box.maxY - 34, width: box.width - 34, height: 18), role: .meta,
              color: chosen ? BarTheme.slabQuiet : BarTheme.secondaryColor)
    }

    private func shelf(chosen: Int, at point: NSPoint, lit: Bool) {
        let cards = [("j", "14 Harbor Street", "Maps"), ("k", "Table for four, Friday at eight", "Notes"),
                     ("l", "harborhouse.com", "Safari")]
        for (index, card) in cards.enumerated() {
            let box = NSRect(x: point.x + CGFloat(index) * 235, y: point.y, width: 206, height: 180)
            self.card(card.0, card.1, card.2, in: box, chosen: index == chosen, lit: lit && index == chosen && !run.done)
        }
    }

    private func board(_ map: StarMap) {
        let view = StarMapView(map)
        let origin = NSPoint(x: (Self.whole.width - view.frame.width) / 2, y: 330)
        slab(NSRect(origin: origin, size: view.frame.size), .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.stage)
        view.setFrameOrigin(origin)
        addSubview(view)
    }

    private static let mails = [("Ana Moreno", "Dinner on Friday", "f"), ("Harbor House", "Your table for four", "g"),
                                ("Sam Okafor", "Photos from Sunday", "h"), ("City Library", "A book is due", "j")]

    private func inbox(lit: String?, chosen: Int? = nil, rows: Int = 4, found: String = "") {
        let box = NSRect(x: 690, y: 150, width: 676, height: 560)
        sheet(box)
        var x = box.minX + 26
        for (title, letter) in [("New", "a"), ("Filter", "s"), ("Archive", "d")] {
            let button = NSRect(x: x, y: box.minY + 22, width: wide(title, .emphasis) + 36, height: 38)
            slab(button, .pane, radius: BarTheme.controlRadius, side: 0)
            words(title, in: button, role: .emphasis, align: .centre, centred: true)
            if let lit {
                key(letter, at: NSPoint(x: button.minX - 12, y: button.minY - 12), lit: lit == letter)
            }
            x = button.maxX + Grid.part
        }
        fill(NSRect(x: box.minX, y: box.minY + 82, width: box.width, height: 1), BarTheme.hairline)
        for (index, mail) in Self.mails.prefix(rows).enumerated() {
            let top = box.minY + 83 + CGFloat(index) * 84
            if index == chosen {
                fill(NSRect(x: box.minX + 1, y: top, width: box.width - 2, height: 83), BarTheme.litWash)
            }
            words(mail.0, in: NSRect(x: box.minX + 58, y: top + 16, width: 400, height: 24), role: .roomTitle)
            let hit = found.isEmpty ? nil : mail.1.range(of: found)
            let place = NSPoint(x: box.minX + 58, y: top + 42)
            let quiet = bitsQuiet(mail.1, hit: hit, at: place)
            if let quiet {
                key("⏎", at: NSPoint(x: quiet.maxX - 12, y: quiet.minY - 24), lit: run.step == 2)
            }
            if let lit {
                key(mail.2, at: NSPoint(x: box.minX + 18, y: top + 20), lit: lit == mail.2)
            }
            fill(NSRect(x: box.minX, y: top + 83, width: box.width, height: 1), BarTheme.hairline)
        }
    }

    private func bitsQuiet(_ text: String, hit: Range<String.Index>?, at point: NSPoint) -> NSRect? {
        words(text, in: NSRect(x: point.x, y: point.y, width: 500, height: 22), role: .body, color: BarTheme.secondaryColor)
        guard let hit else { return nil }
        let before = wide(String(text[..<hit.lowerBound]), .body)
        let width = wide(String(text[hit]), .body)
        let rect = NSRect(x: point.x + before, y: point.y, width: width, height: 20)
        fill(NSRect(x: rect.minX, y: rect.maxY + 1, width: width, height: KeyMark.underline), BarTheme.accent)
        return rect
    }

    private func menu() {
        let box = NSRect(x: 796, y: 226, width: 270, height: 208)
        slab(box, .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.large)
        for (index, (letter, title)) in [("a", "Unread"), ("s", "Flagged"), ("d", "From people"), ("f", "With files")].enumerated() {
            let top = box.minY + Grid.close + CGFloat(index) * 48
            key(letter, at: NSPoint(x: box.minX + 18, y: top + 12), lit: letter == "d")
            words(title, in: NSRect(x: box.minX + 62, y: top, width: 190, height: 48), role: .title, centred: true)
        }
    }

    private func options() {
        let box = NSRect(x: 925, y: 656, width: 206, height: 136)
        slab(box, .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.large)
        for (index, (letter, title)) in [("k", "Keep"), ("e", "Edit"), ("d", "Delete")].enumerated() {
            let top = box.minY + Grid.close + CGFloat(index) * 40
            key(letter, at: NSPoint(x: box.minX + 16, y: top + 8))
            words(title, in: NSRect(x: box.minX + 58, y: top, width: 130, height: 40), role: .body, centred: true)
        }
    }

    private func bar(_ glyph: Glyph?, _ text: String, app name: String? = nil, lead: String? = nil, typing: Bool = true) {
        let words = wide(text, .roomTitle)
        let width = 26 + 36 + words + 14 + (name == nil ? 0 : 40) + 20
        let box = NSRect(x: 1028 - width / 2, y: 758, width: width, height: 52)
        slab(box, .pane, radius: box.height / 2, side: 0)
        var x = box.minX + 26
        if let glyph {
            self.glyph(glyph, at: NSPoint(x: x, y: box.minY + 15), size: 22)
        }
        if let lead {
            self.words(lead, in: NSRect(x: x, y: box.minY, width: 30, height: box.height), role: .roomTitle,
                       color: BarTheme.secondaryColor, centred: true)
        }
        x += 36
        self.words(text, in: NSRect(x: x, y: box.minY, width: words + 8, height: box.height), role: .roomTitle, centred: true)
        x += words + 3
        if typing {
            fill(NSRect(x: x, y: box.minY + 14, width: 2, height: 24), BarTheme.ink)
        }
        if let name {
            app(name, in: NSRect(x: x + 16, y: box.minY + 14, width: 24, height: 24))
        }
    }

    private func clipped(_ rect: NSRect) -> Canvas {
        let inside = Canvas(size: rect.size)
        inside.wantsLayer = true
        inside.layer?.masksToBounds = true
        inside.layer?.cornerRadius = BarTheme.surfaceRadius
        inside.setFrameOrigin(rect.origin)
        addSubview(inside)
        return inside
    }

    private func page(aimed: Bool) {
        let box = NSRect(x: 690, y: 150, width: 676, height: 560)
        sheet(box)
        let inside = clipped(box)
        let side = NSRect(x: 0, y: 0, width: 210, height: box.height)
        if aimed {
            inside.fill(side, BarTheme.litWash)
        }
        inside.fill(NSRect(x: side.maxX, y: 0, width: 1, height: box.height), BarTheme.hairline)
        let places = ["Places", "Food", "Trains", "Weather", "Letters", "Maps", "Walks", "Notes", "Photos", "Music", "Books"]
        for (index, name) in places.enumerated() {
            let line = NSRect(x: 26, y: 26 + CGFloat(index) * 46, width: 170, height: 24)
            inside.words(name, in: line, role: .title)
            if name == "Trains", !run.typed.isEmpty, !run.done, name.lowercased().hasPrefix(run.typed) {
                let width = wide(String(name.prefix(run.typed.count)), .title)
                inside.fill(NSRect(x: line.minX, y: line.maxY, width: width, height: KeyMark.underline), BarTheme.accent)
                inside.key("⏎", at: NSPoint(x: line.minX + wide(name, .title) + Grid.close, y: line.minY),
                           lit: run.step == 2)
            }
        }
        let x: CGFloat = 244, width: CGFloat = 398
        let top = 30 - run.scrolled
        let text = clippedText(inside, from: side.maxX + 1)
        text.words("A weekend by the harbor", in: NSRect(x: x - side.maxX, y: top, width: width, height: 32), role: .largeFigure)
        lines(5, in: NSRect(x: x - side.maxX, y: top + 52, width: width, height: 0), on: text)
        text.well(NSRect(x: x - side.maxX, y: top + 190, width: width, height: 130))
        lines(6, in: NSRect(x: x - side.maxX, y: top + 350, width: width, height: 0), on: text)
        text.words("Where to eat", in: NSRect(x: x - side.maxX, y: top + 516, width: width, height: 32), role: .largeFigure)
        lines(10, in: NSRect(x: x - side.maxX, y: top + 566, width: width, height: 0), on: text)
        text.words("The way home", in: NSRect(x: x - side.maxX, y: top + 820, width: width, height: 32), role: .largeFigure)
        lines(9, in: NSRect(x: x - side.maxX, y: top + 870, width: width, height: 0), on: text)
    }

    private func clippedText(_ inside: Canvas, from x: CGFloat) -> Canvas {
        let text = Canvas(size: NSSize(width: inside.frame.width - x, height: inside.frame.height))
        text.setFrameOrigin(NSPoint(x: x, y: 0))
        inside.addSubview(text)
        return text
    }

    private func note(_ text: [String]) {
        let box = NSRect(x: 690, y: 150, width: 676, height: 230)
        sheet(box)
        words("Dinner on Friday", in: NSRect(x: 724, y: 178, width: 400, height: 30), role: .largeFigure)
        words("To Ana Moreno", in: NSRect(x: 724, y: 210, width: 400, height: 22), role: .body, color: BarTheme.secondaryColor)
        var last = NSRect.zero
        for (index, line) in text.enumerated() {
            last = bits([Bit(text: line)], at: NSPoint(x: 724, y: 256 + CGFloat(index) * 32))[0]
        }
        caret(after: last)
    }

    private func bring() {
        note(["We are at 14 Harbor Street."] + [run.done ? "Come on the 5:40" : "Come on the"])
        guard run.step > 0, !run.done else { return }
        if !run.typed.isEmpty {
            let found = [("⏎", "The 5:40 gets in just before", "Mail, Jo Park"), ("⌥K", "5:40 to the harbor, platform 2", "Safari, Train times")]
            for (index, hit) in found.enumerated() {
                card(hit.0, hit.1, hit.2, in: NSRect(x: 690 + CGFloat(index) * 262, y: 450, width: 236, height: 180),
                     chosen: index == 0, lit: index == 0 && run.step == 2)
            }
        }
        bar(nil, run.typed, lead: "=")
    }

    private func story() {
        let last = run.scene.picture == .lastWord
        sheet(NSRect(x: 690, y: 210, width: 676, height: 330))
        let start = NSPoint(x: 734, y: 256)
        let step: CGFloat = 48
        let seeks = last ? "station" : "the"
        let seen = !run.typed.isEmpty && !run.done
        let part = run.typed
        let mark = seen ? BarTheme.accent : nil
        let other = seen ? BarTheme.secondaryColor : nil
        func word(_ line: NSColor?, wash: Bool = false) -> [Bit] {
            [Bit(text: part, wash: wash, line: line), Bit(text: String(seeks.dropFirst(part.count)), wash: wash)]
        }
        let chosen = last || run.done
        let through = last && (run.done || part == "station")
        var the = chosen ? [Bit(text: "the", wash: true)] : word(mark)
        if last, through {
            the = [Bit(text: "the", wash: true)]
        }
        let later = last ? [Bit(text: "the")] : word(other)
        let first = bits([Bit(text: "We found ")] + the + [Bit(text: " place by accident, walking", wash: through)],
                         at: start, role: .field)
        let station = last ? word(through ? nil : mark, wash: through) : [Bit(text: "station")]
        let back = [Bit(text: "back from ", wash: through)] + (last ? [Bit(text: "the", wash: through)] : word(other))
            + [Bit(text: " ", wash: through)] + station + [Bit(text: ". It closes at ten, but")]
        let second = bits(back, at: NSPoint(x: start.x, y: start.y + step), role: .field)
        bits([Bit(text: "they will keep a table if you call before")], at: NSPoint(x: start.x, y: start.y + step * 2), role: .field)
        bits([Bit(text: "noon. Ask for ")] + later + [Bit(text: " one by ")] + later + [Bit(text: " window.")],
             at: NSPoint(x: start.x, y: start.y + step * 3), role: .field)
        if seen {
            let at = last ? second[4] : first[2]
            key("⏎", at: NSPoint(x: at.maxX - 12, y: at.minY - 24), lit: run.step == 1)
        }
        if run.done {
            bar(.select, last ? "Copied" : "", app: "Safari", typing: !last)
        } else {
            bar(.select, run.typed, app: "Safari")
        }
    }
}
