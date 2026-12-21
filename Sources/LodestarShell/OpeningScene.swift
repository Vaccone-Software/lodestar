import AppKit
import LodestarConfig
import LodestarCore

package final class OpeningScene: Canvas {
    static let whole = NSSize(width: 1470, height: 956)
    private static let left: CGFloat = 104
    private static let picture = NSRect(x: 690, y: 226, width: 676, height: 476)
    private static let besideLeft = NSRect(x: 690, y: 226, width: 330, height: 476)
    private static let besideRight = NSRect(x: 1036, y: 226, width: 330, height: 476)
    private static let movedNotes = NSRect(x: 770, y: 306, width: 288, height: 250)
    private static let movedMail = NSRect(x: 996, y: 284, width: 288, height: 290)
    private static let tall = NSRect(x: 690, y: 150, width: 676, height: 560)
    private static let letter = NSRect(x: 690, y: 150, width: 676, height: 230)
    private static let tale = NSRect(x: 690, y: 210, width: 676, height: 330)
    private static let dictated = NSRect(x: 756, y: 560, width: 544, height: 118)
    private static let filters = NSRect(x: 796, y: 226, width: 270, height: 208)
    private static let choices = NSRect(x: 925, y: 318, width: 290, height: 172)
    private static let choice: CGFloat = 36
    private static let writing = NSRect(x: 690, y: 150, width: 330, height: 230)
    private static let booking = NSRect(x: 1036, y: 150, width: 330, height: 230)
    private static let search = NSRect(x: 690, y: 444, width: 676, height: BarTheme.bandHeight)
    private static let barLine: CGFloat = 758
    private static let barHeight: CGFloat = 52
    private static let laidShelf = NSPoint(x: 690, y: 500)
    private static let shelfOverMail = NSRect(x: 714, y: 490, width: 628, height: 180)
    private static let cardSize = NSSize(width: 206, height: 180)
    private static let cardStep: CGFloat = 235
    private static let top: CGFloat = 56
    private static let right: CGFloat = 1366
    private static let dots = NSPoint(x: 104, y: 884)
    private static let dotStep: CGFloat = Grid.group
    private static let greeting: CGFloat = 62
    private static let wideSay = NSRect(x: 104, y: 100, width: 1200, height: 80)
    private static let column = NSSize(width: 530, height: 600)
    private static let capsLine: CGFloat = 520
    private static let board: CGFloat = 1262
    private static let mapTop: CGFloat = 330
    private static let bigStar = NSPoint(x: 735, y: 560)
    private static let bigStarSize: CGFloat = 300
    private static let cap: CGFloat = 84
    private static let capStep: CGFloat = 93
    private static let capStar: CGFloat = 50
    private static let keyboard: CGFloat = 14.5
    private static let touchSurface = NSSize(width: 520, height: 340)
    private static let touchShift: CGFloat = 52
    private static let tab = NSPoint(x: 22, y: 34)
    private static let send = NSSize(width: 78, height: 38)
    private static let glyph: CGFloat = 22
    private static let inset: CGFloat = Grid.margin + Grid.tight
    private static let leading: CGFloat = 34
    private static let taleLeading: CGFloat = 64
    private static let stroke: CGFloat = 9
    private static let strokeStep: CGFloat = 23
    private static let shares: [CGFloat] = [0.96, 0.88, 1, 0.74, 0.92, 0.6]
    private static let toolbar: CGFloat = 82
    private static let row: CGFloat = 84
    private static let rowText: CGFloat = 58
    private static let aside: CGFloat = 210
    private static let place: CGFloat = 46
    private static let photo: CGFloat = 130
    private static let icon: CGFloat = 24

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
            glyph(door.glyph, at: NSPoint(x: Self.left, y: Self.top), size: Self.glyph)
            line(door.name, at: NSPoint(x: Self.left + Self.inset, y: Self.top), role: .roomTitle)
        }
        if !run.scene.caps.contains(.key("esc")) {
            let word = "Skip"
            let text = Self.right - wide(word, .body).rounded(.up)
            line(word, at: NSPoint(x: text, y: Self.top), color: BarTheme.secondaryColor)
            key("esc", at: NSPoint(x: text - Grid.close - Key.width(of: "esc"), y: Self.top))
        }
        for index in run.scenes.indices {
            let dot = NSRect(x: Self.dots.x + CGFloat(index) * Self.dotStep, y: Self.dots.y, width: Grid.close, height: Grid.close)
            fill(dot, index == run.index ? BarTheme.ink : BarTheme.wellEdge, radius: dot.height / 2)
        }
    }

    private func wide(_ text: String, _ role: BarTheme.Role) -> CGFloat {
        BarTheme.width(of: text, in: role, night: BarTheme.isNight(effectiveAppearance))
    }

    private func greet() {
        var middle = NSRect(x: 0, y: Self.greeting, width: Self.whole.width, height: Self.whole.height)
        middle.origin.y += say(run.scene.say, in: middle, as: .greet, align: .centre) + Grid.part
        words(run.scene.sub, in: middle, role: .field,
              color: BarTheme.secondaryColor, align: .centre)
    }

    private func wide() {
        let height = say(run.scene.say, in: Self.wideSay)
        caps(at: NSPoint(x: Self.wideSay.minX, y: Self.wideSay.minY + height + Grid.section))
    }

    private func sentences(_ text: String, in room: CGFloat) -> String {
        text.components(separatedBy: ". ").reduce(into: "") { lines, next in
            guard !lines.isEmpty else {
                lines = next
                return
            }
            let line = lines.components(separatedBy: "\n").last ?? ""
            lines += wide("\(line). \(next)", .field) <= room ? ". \(next)" : ".\n\(next)"
        }
    }

    private func column() {
        let width = Self.column.width
        let probe = Canvas(size: Self.whole)
        probe.appearance = effectiveAppearance
        let room = NSRect(origin: .zero, size: Self.column)
        let say = probe.say(run.scene.say, in: room)
        let text = sentences(run.scene.sub, in: width - Grid.margin)
        let sub = text.isEmpty ? 0 : probe.words(text, in: room.insetBy(dx: Grid.group, dy: 0), role: .field)
        let gap = Grid.section
        var y = Self.capsLine - gap - (sub > 0 ? sub + gap : 0) - say
        y += self.say(run.scene.say, in: NSRect(x: Self.left, y: y, width: width, height: say)) + gap
        if sub > 0 {
            words(text, in: NSRect(x: Self.left, y: y, width: width - Grid.margin, height: sub), role: .field,
                  color: BarTheme.secondaryColor)
        }
        caps(at: NSPoint(x: Self.left, y: Self.capsLine))
    }

    private func caps(at start: NSPoint) {
        var x = start.x
        let face = NSRect(x: 0, y: start.y, width: Self.column.width, height: KeySize.stage.faceHeight)
        func lit(_ step: Int?) -> Bool {
            step == run.step && !run.done && !run.wantsStar
        }
        func quiet(_ step: Int?) -> Bool {
            step.map { $0 > run.step || ($0 == run.step && run.wantsStar) } ?? false
        }
        func say(_ text: String, _ role: BarTheme.Role, _ color: NSColor) {
            let width = wide(text, role) + Grid.hair
            words(text, in: NSRect(x: x, y: face.minY, width: width, height: face.height), role: role, color: color,
                  centred: true)
            x += width + Grid.part
        }
        for cap in run.scene.caps {
            switch cap {
            case .star:
                x += key("lode", at: NSPoint(x: x, y: start.y), size: .stage, pressed: run.starDown).width + Grid.close
            case let .key(legend, step):
                let moving = (legend == "j" && run.moving > 0) || (legend == "k" && run.moving < 0)
                x += key(legend, at: NSPoint(x: x, y: start.y), size: .stage, lit: lit(step), quiet: quiet(step),
                         pressed: moving).width + Grid.close
            case let .typed(word, step):
                x += key(word, at: NSPoint(x: x, y: start.y), size: .stage, lit: lit(step), quiet: quiet(step)).width + Grid.close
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
        case .windows:
            if run.done {
                pair([("Mail", Self.besideLeft), ("Notes", Self.besideRight)])
            } else {
                desk(front: step == 1 ? "Mail" : "Notes")
            }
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
                shelf(chosen: 0, over: Self.shelfOverMail, lit: true)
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
                star(centre: Self.bigStar, size: Self.bigStarSize)
            }
        case .inbox: inbox(lit: step == 0 ? "F" : nil, chosen: step == 1 ? 0 : nil)
        case .menu:
            inbox(lit: step == 0 ? "S" : nil, only: step == 2 ? ["Ana Moreno", "Sam Okafor"] : nil)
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
                shelf(chosen: 0, at: Self.laidShelf, lit: true)
            }
        case .options:
            note(["We are at 14 Harbor Street."])
            shelf(chosen: run.done ? 0 : 1, at: Self.laidShelf, lit: step == 0, without: run.done ? 1 : nil)
            if step == 1 {
                options()
            }
        case .bring: bring()
        case .marked:
            desk(front: "Mail")
            mail(said: true, marked: !run.done, fixed: run.done)
        case .layout: layout(moved: run.index == 1 && !run.done, saved: run.index == 0 && run.done)
        case .firstWord, .lastWord: story()
        case .panel:
            if let door = run.opening.door {
                let view = DoorKeysView(door)
                let origin = NSPoint(x: Self.picture.midX - view.frame.width / 2, y: (Self.whole.height - view.frame.height) / 2)
                slab(NSRect(origin: origin, size: view.frame.size), .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.stage)
                view.setFrameOrigin(origin)
                addSubview(view)
            }
        }
    }

    private func keyboard() {
        let unit = Self.cap, gap = Self.capStep - Self.cap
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
        let start = ((Self.whole.width - span(Self.keyboard)) / 2).rounded()
        let pressed = run.starDown || run.done
        for (index, row) in rows.enumerated() {
            var x = start
            let y = Self.mapTop + CGFloat(index) * Self.capStep
            for (place, (legend, units)) in row.enumerated() {
                let box = NSRect(x: x, y: y, width: span(units), height: unit)
                x = box.maxX + gap
                if index == 3, place == (map.trigger == .leftCommand ? 3 : 5) {
                    let lifted = box.offsetBy(dx: 0, dy: -Grid.tight)
                    slab(lifted, .star, side: Grid.close, pressed: pressed)
                    let drop = pressed ? Grid.close - Ceramic.Side.pressed : 0
                    star(centre: NSPoint(x: lifted.midX, y: lifted.midY - Grid.close + drop), size: Self.capStar, onSlab: true)
                    let low = NSRect(x: lifted.minX, y: lifted.maxY - Grid.section + drop, width: lifted.width, height: Grid.group)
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
                        words(legend, in: NSRect(x: box.minX + Grid.part, y: box.maxY - Grid.section - Grid.hair,
                                                 width: box.width - Grid.section, height: Grid.group), role: .meta, color: BarTheme.secondaryColor,
                              align: place == row.count - 1 ? .right : .left)
                    }
                }
            }
        }
        let pad = NSRect(origin: NSPoint(x: (Self.whole.width - Self.touchSurface.width) / 2 - Self.touchShift,
                                         y: Self.mapTop + CGFloat(rows.count) * Self.capStep + Grid.part), size: Self.touchSurface)
        outline(pad, radius: BarTheme.surfaceRadius)
    }

    private func layout(moved: Bool, saved: Bool) {
        let screen = Self.picture
        outline(screen, radius: BarTheme.surfaceRadius)
        let room = screen.insetBy(dx: Grid.margin, dy: Grid.margin)
        let half = ((room.width - Grid.margin) / 2).rounded()
        var left = NSRect(x: room.minX, y: room.minY, width: half, height: room.height)
        var right = NSRect(x: room.maxX - half, y: room.minY, width: half, height: room.height)
        if moved {
            right = Self.movedNotes
            left = Self.movedMail
        }
        pair([("Notes", right), ("Mail", left)])
        if saved {
            line("Saved on W", at: NSPoint(x: screen.minX, y: screen.maxY + Grid.section), color: BarTheme.secondaryColor)
        }
    }

    private func pair(_ windows: [(String, NSRect)]) {
        for (name, rect) in windows {
            sheet(rect)
            let text = rect.insetBy(dx: Grid.margin, dy: Grid.margin)
            line(name, at: text.origin, role: .emphasis)
            lines(3, from: NSPoint(x: text.minX, y: text.minY + Grid.column), width: text.width)
        }
    }

    private func sheet(_ rect: NSRect) {
        slab(rect, .key, radius: BarTheme.surfaceRadius, side: Ceramic.Side.stage)
    }

    private func desk(front: String) {
        let behind = ["Notes", "Safari", "Mail"].filter { $0 != front }
        for (index, name) in behind.enumerated() {
            let shift = CGFloat(behind.count - index)
            let rect = Self.picture.offsetBy(dx: Self.tab.x * shift, dy: -Self.tab.y * shift)
            slab(rect, .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.stage)
            line(name, at: NSPoint(x: rect.minX + Grid.margin, y: rect.minY + Grid.close), role: .emphasis,
                 color: BarTheme.secondaryColor)
        }
        if front == "Mail" {
            mail()
        } else {
            sheet(Self.picture)
            let text = Self.picture.insetBy(dx: Self.inset, dy: Grid.margin)
            line("Things to bring", at: text.origin, role: .largeFigure)
            lines(6, from: NSPoint(x: text.minX, y: text.minY + Grid.column + Grid.group), width: text.width)
        }
    }

    private func lines(_ count: Int, from point: NSPoint, width: CGFloat, on canvas: Canvas? = nil) {
        for index in 0 ..< count {
            let line = NSRect(x: point.x, y: point.y + CGFloat(index) * Self.strokeStep, width: width * Self.shares[index % Self.shares.count],
                              height: Self.stroke)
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
        let font = role.font(in: effectiveAppearance)
        let height = ceil(font.ascender - font.descender)
        var read = ""
        let rects = bits.map { bit in
            let from = wide(read, role)
            read += bit.text
            return NSRect(x: point.x + from, y: point.y, width: wide(read, role) - from, height: height)
        }
        for (bit, rect) in zip(bits, rects) where bit.wash {
            fill(rect.insetBy(dx: 0, dy: -Grid.hair), BarTheme.litWash)
        }
        line(read, at: point, role: role)
        for (bit, rect) in zip(bits, rects) {
            if let line = bit.line {
                fill(NSRect(x: rect.minX, y: rect.maxY + 1, width: rect.width, height: KeyMark.underline), line)
            }
        }
        return rects
    }

    private func caret(after rect: NSRect) {
        fill(NSRect(x: rect.maxX + Grid.hair, y: rect.minY - 1, width: Grid.hair, height: rect.height + Grid.hair), BarTheme.accent)
    }

    private func mail(said: Bool = false, marked: Bool = false, fixed: Bool = false, address: Bool = false,
                      hinted: Bool = false)
    {
        let box = Self.picture
        sheet(box)
        let x = box.minX + Self.inset
        let y = head(in: box)
        let send = NSRect(origin: NSPoint(x: box.maxX - Self.inset - Self.send.width, y: box.minY + Grid.margin), size: Self.send)
        slab(send, .star, radius: BarTheme.controlRadius, side: Ceramic.Side.row)
        words("Send", in: send, role: .emphasis, color: BarTheme.slabInk, align: .centre, centred: true)
        fill(NSRect(x: x, y: y, width: box.width - Self.inset * 2, height: 1), BarTheme.hairline)
        let text = y + Grid.section
        let word = fixed || spellsWell ? "really" : "realy"
        let first = bits([Bit(text: "Hi Ana, I’m "), Bit(text: word, line: marked ? BarTheme.accent : nil),
                          Bit(text: " glad you can come.")], at: NSPoint(x: x, y: text))
        var last = first[2]
        if said {
            last = bits([Bit(text: "Dinner is at eight, and the table is under my name.")], at: NSPoint(x: x, y: text + Self.leading))[0]
        }
        if address {
            last = bits([Bit(text: "14 Harbor Street")], at: NSPoint(x: x, y: text + Self.leading * 2))[0]
        }
        if !marked, !hinted {
            caret(after: last)
        }
        if marked {
            key("j", at: NSPoint(x: first[1].midX - Grid.part, y: first[1].minY - Grid.section - Grid.hair))
        }
        if hinted {
            key("F", at: NSPoint(x: send.minX - Grid.part, y: send.minY - Grid.part), lit: true)
            for (index, legend) in ["S", "D"].enumerated() {
                let shift = CGFloat(index + 1)
                key(legend, at: NSPoint(x: box.minX + Self.tab.x * shift + Grid.half,
                                        y: box.minY - Self.tab.y * shift + Grid.half))
            }
        }
    }

    private func head(_ text: String = "Dinner on Friday", _ under: String = "To Ana Moreno", in box: NSRect) -> CGFloat {
        let at = NSPoint(x: box.minX + Self.inset, y: box.minY + Grid.margin)
        let title = line(text, at: at, role: .largeFigure)
        let to = NSPoint(x: at.x, y: at.y + title.height + Grid.hair)
        return to.y + line(under, at: to, color: BarTheme.secondaryColor).height + Grid.group
    }

    private func draft() {
        let box = Self.dictated
        slab(box, .pane, radius: BarTheme.surfaceRadius, side: 0)
        let inner = box.insetBy(dx: Grid.section, dy: Grid.section)
        let heard = "Dinner is at eight, and the table"
        line(heard, at: inner.origin, role: .title)
        line("is under my name.", at: NSPoint(x: inner.minX + wide(heard + " ", .title), y: inner.minY), role: .title,
             color: BarTheme.secondaryColor)
        let icon = NSRect(x: inner.minX, y: inner.maxY - Self.icon, width: Self.icon, height: Self.icon)
        app("Mail", in: icon)
        line("Mail", at: NSPoint(x: icon.maxX + Grid.close, y: icon.minY + Grid.hair))
        key("⏎", at: NSPoint(x: inner.maxX - Grid.margin, y: icon.minY), lit: true)
    }

    private static let homes = ["Mail": "/System/Applications/Mail.app", "Maps": "/System/Applications/Maps.app",
                                "Notes": "/System/Applications/Notes.app", "Safari": "/Applications/Safari.app"]

    private func app(_ name: String, in rect: NSRect) {
        guard let path = Self.homes[name] else { return }
        picture(NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path), in: rect)
    }

    private func card(_ legend: String, _ text: String, _ from: String, in box: NSRect, chosen: Bool, lit: Bool) {
        slab(box, chosen ? .star : .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.large)
        let inner = box.insetBy(dx: Grid.group, dy: Grid.group)
        let height = key(legend, at: inner.origin, lit: lit).height
        words(text, in: NSRect(x: inner.minX, y: inner.minY + height + Grid.part, width: inner.width, height: inner.height),
              role: .label, color: chosen ? BarTheme.slabInk : BarTheme.ink)
        line(from, at: NSPoint(x: inner.minX, y: inner.maxY - Grid.group), role: .meta,
             color: chosen ? BarTheme.slabQuiet : BarTheme.secondaryColor)
    }

    private func shelf(chosen: Int, at point: NSPoint, lit: Bool, without gone: Int? = nil) {
        shelf(chosen: chosen, over: NSRect(origin: point, size: NSSize(width: Self.cardStep * 2 + Self.cardSize.width, height: Self.cardSize.height)),
              lit: lit, without: gone)
    }

    private func shelf(chosen: Int, over room: NSRect, lit: Bool, without gone: Int? = nil) {
        var cards: [(text: String, from: String)] = [
            ("14 Harbor Street", "Maps"), ("Table for four, Friday at eight", "Notes"), ("harborhouse.com", "Safari"),
        ]
        if let gone {
            cards.remove(at: gone)
        }
        let letters = ["j", "k", "l"]
        let gap = min(Self.cardStep - Self.cardSize.width, Grid.group)
        let width = room.width < Self.picture.width ? (room.width - gap * 2) / 3 : Self.cardSize.width
        let step = (room.width - width) / 2
        for (index, card) in cards.enumerated() {
            let box = NSRect(x: room.minX + CGFloat(index) * step, y: room.minY, width: width, height: room.height)
            self.card(letters[index], card.text, card.from, in: box, chosen: index == chosen, lit: lit && index == chosen && !run.done)
        }
    }

    private func board(_ map: StarMap) {
        let view = StarMapView(map, widest: Self.board, largest: .greatestFiniteMagnitude)
        let origin = NSPoint(x: ((Self.whole.width - view.frame.width) / 2).rounded(), y: Self.mapTop)
        slab(NSRect(x: (Self.whole.width - Self.board) / 2, y: origin.y, width: Self.board, height: view.frame.height), .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.stage)
        view.setFrameOrigin(origin)
        addSubview(view)
    }

    private static let mails = [("Ana Moreno", "Dinner on Friday", "F"), ("Harbor House", "Your table for four", "G"),
                                ("Sam Okafor", "Photos from Sunday", "H"), ("City Library", "A book is due", "J")]

    private func inbox(lit: String?, chosen: Int? = nil, only: [String]? = nil, found: String = "") {
        let box = Self.tall
        sheet(box)
        var x = box.minX + Grid.section
        for (title, letter) in [("New", "A"), ("Filter", "S"), ("Archive", "D")] {
            let button = NSRect(x: x, y: box.minY + Grid.section, width: wide(title, .emphasis) + Self.inset, height: Self.send.height)
            slab(button, .pane, radius: BarTheme.controlRadius, side: 0)
            words(title, in: button, role: .emphasis, align: .centre, centred: true)
            if let lit {
                key(letter, at: NSPoint(x: button.minX - Grid.part, y: button.minY - Grid.part), lit: lit == letter)
            }
            x = button.maxX + Grid.part
        }
        fill(NSRect(x: box.minX, y: box.minY + Self.toolbar, width: box.width, height: 1), BarTheme.hairline)
        let shown = Self.mails.filter { only?.contains($0.0) ?? true }
        for (index, mail) in shown.enumerated() {
            let top = box.minY + Self.toolbar + 1 + CGFloat(index) * Self.row
            if index == chosen {
                fill(NSRect(x: box.minX, y: top, width: box.width, height: Self.row - 1), BarTheme.litWash)
            }
            let from = NSPoint(x: box.minX + Self.rowText, y: top + Grid.group)
            let height = line(mail.0, at: from, role: .roomTitle).height
            let hit = found.isEmpty ? nil : mail.1.range(of: found)
            let returns = run.step == 2
            let place = NSPoint(x: from.x, y: from.y + height + Grid.hair)
            let quiet = bitsQuiet(mail.1, hit: hit, at: place)
            if let quiet {
                key("⏎", at: NSPoint(x: place.x + wide(mail.1, .body) + Grid.part, y: quiet.minY - Grid.hair), lit: returns)
            }
            if let lit {
                key(mail.2, at: NSPoint(x: box.minX + Grid.group, y: top + Grid.group + Grid.tight), lit: lit == mail.2)
            }
            fill(NSRect(x: box.minX, y: top + Self.row - 1, width: box.width, height: 1), BarTheme.hairline)
        }
    }

    private func bitsQuiet(_ text: String, hit: Range<String.Index>?, at point: NSPoint) -> NSRect? {
        let height = line(text, at: point, color: BarTheme.secondaryColor).height
        guard let hit else { return nil }
        let before = wide(String(text[..<hit.lowerBound]), .body)
        let width = wide(String(text[hit]), .body)
        let rect = NSRect(x: point.x + before, y: point.y, width: width, height: height)
        fill(NSRect(x: rect.minX, y: rect.maxY + 1, width: width, height: KeyMark.underline), BarTheme.accent)
        return rect
    }

    private func menu() {
        list([("A", "Unread"), ("S", "Flagged"), ("D", "From people"), ("F", "With files")], in: Self.filters, role: .title, lit: "D")
    }

    private func options() {
        let box = Self.choices
        slab(box, .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.large)
        let rows: [(Glyph, String, String)] = [(.pin, "Keep", "k"), (.edit, "Edit", "e"), (.delete, "Delete", "d"),
                                               (.neverSave, "Never save from this app", "x")]
        let inner = box.insetBy(dx: Grid.group, dy: Grid.close)
        for (index, (mark, title, letter)) in rows.enumerated() {
            let last = CGFloat(index / 2) * Grid.part
            let row = NSRect(x: inner.minX, y: inner.minY + CGFloat(index) * Self.choice + last, width: inner.width, height: Self.choice)
            glyph(mark, at: NSPoint(x: row.minX, y: row.midY - BarTheme.inputGlyph / 2))
            words(title, in: row.offsetBy(dx: Grid.margin, dy: 0), role: .body, centred: true)
            key(letter, at: NSPoint(x: row.maxX - Key.width(of: letter), y: row.midY - Grid.part), lit: letter == "d")
        }
        fill(NSRect(x: box.minX + Grid.close, y: box.midY, width: box.width - Grid.group, height: 1), BarTheme.hairline)
    }

    private func list(_ rows: [(String, String)], in box: NSRect, role: BarTheme.Role, lit: String? = nil) {
        slab(box, .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.large)
        let inner = box.insetBy(dx: Grid.group, dy: Grid.close)
        let height = inner.height / CGFloat(rows.count)
        for (index, (letter, title)) in rows.enumerated() {
            let row = NSRect(x: inner.minX, y: inner.minY + CGFloat(index) * height, width: inner.width, height: height)
            key(letter, at: NSPoint(x: row.minX, y: row.midY - Grid.part), lit: letter == lit)
            words(title, in: row.offsetBy(dx: Self.inset + Grid.tight, dy: 0), role: role, centred: true)
        }
    }

    private func bar(_ glyph: Glyph?, _ text: String, app name: String? = nil, typing: Bool = true) {
        let words = wide(text, .roomTitle)
        let tail = name == nil ? 0 : Grid.group + Self.icon
        let width = Grid.section + Self.inset + words + tail + Grid.section
        let box = NSRect(x: Self.picture.midX - width / 2, y: Self.barLine, width: width, height: Self.barHeight)
        slab(box, .pane, radius: box.height / 2, side: 0)
        var x = box.minX + Grid.section
        if let glyph {
            self.glyph(glyph, at: NSPoint(x: x, y: box.midY - Self.glyph / 2), size: Self.glyph)
        }
        x += Self.inset
        self.words(text, in: NSRect(x: x, y: box.minY, width: words + Grid.close, height: box.height), role: .roomTitle,
                   centred: true)
        x += words + Grid.hair
        let inner = NSRect(x: x, y: box.midY - Self.icon / 2, width: Self.icon, height: Self.icon)
        if typing {
            fill(NSRect(x: x, y: inner.minY, width: Grid.hair, height: inner.height), BarTheme.ink)
        }
        if let name {
            app(name, in: inner.offsetBy(dx: Grid.group, dy: 0))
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
        let box = Self.tall
        sheet(box)
        let inside = clipped(box)
        let side = NSRect(x: 0, y: 0, width: Self.aside, height: box.height)
        if aimed {
            inside.fill(side, BarTheme.litWash)
        }
        inside.fill(NSRect(x: side.maxX, y: 0, width: 1, height: box.height), BarTheme.hairline)
        let places = ["Places", "Food", "Trains", "Weather", "Letters", "Maps", "Walks", "Notes", "Photos", "Music", "Books"]
        for (index, name) in places.enumerated() {
            let at = NSPoint(x: Grid.section, y: Grid.section + CGFloat(index) * Self.place)
            let size = inside.line(name, at: at, role: .title)
            if name == "Trains", !run.typed.isEmpty, !run.done, name.lowercased().hasPrefix(run.typed) {
                let width = wide(String(name.prefix(run.typed.count)), .title)
                inside.fill(NSRect(x: at.x, y: at.y + size.height, width: width, height: KeyMark.underline), BarTheme.accent)
                inside.key("⏎", at: NSPoint(x: at.x + size.width + Grid.close, y: at.y), lit: name.count == run.typed.count)
            }
        }
        let text = clippedText(inside, from: side.maxX + 1)
        let width = text.frame.width - Grid.margin * 2
        var at = NSPoint(x: Grid.margin, y: Grid.margin - run.scrolled)
        func part(_ title: String?, _ count: Int) {
            if let title {
                at.y += text.line(title, at: at, role: .largeFigure).height + Grid.section
            }
            lines(count, from: at, width: width, on: text)
            at.y += CGFloat(count) * Self.strokeStep + Grid.section
        }
        part("A weekend by the harbor", 5)
        text.well(NSRect(origin: at, size: NSSize(width: width, height: Self.photo)))
        at.y += Self.photo + Grid.margin
        part(nil, 6)
        part("Where to eat", 10)
        part("The way home", 9)
    }

    private func clippedText(_ inside: Canvas, from x: CGFloat) -> Canvas {
        let text = Canvas(size: NSSize(width: inside.frame.width - x, height: inside.frame.height))
        text.setFrameOrigin(NSPoint(x: x, y: 0))
        inside.addSubview(text)
        return text
    }

    private func note(_ text: [String], in box: NSRect = OpeningScene.letter) {
        sheet(box)
        let y = head(in: box) + Grid.group
        var last = NSRect.zero
        for (index, line) in text.enumerated() {
            last = bits([Bit(text: line)], at: NSPoint(x: box.minX + Self.inset, y: y + CGFloat(index) * Self.leading))[0]
        }
        caret(after: last)
    }

    private func bring() {
        note(["We are at 14 Harbor Street.", run.done ? "Our booking is HX4192" : "Our booking is"], in: Self.writing)
        let typed = run.done ? "" : run.typed
        page(booking: typed)
        guard !run.done else { return }
        guard run.step > 0 else {
            shelf(chosen: 0, at: Self.laidShelf, lit: false)
            return
        }
        let found = run.step == 2
        let box = Self.search
        slab(box, .pane, radius: BarTheme.controlRadius, side: 0)
        well(box.insetBy(dx: Grid.tight, dy: Grid.tight), radius: BarTheme.controlRadius)
        let x = box.minX + Grid.group
        words(typed, in: NSRect(x: x, y: box.minY, width: box.width, height: box.height), role: .field, centred: true)
        let caret = typed.isEmpty ? 0 : wide(typed, .field)
        fill(NSRect(x: x + caret + Grid.hair, y: box.midY - Self.icon / 2, width: Grid.hair, height: Self.icon), BarTheme.accent)
        if found {
            words("1 found", in: box.insetBy(dx: Grid.group, dy: 0), role: .body, color: BarTheme.secondaryColor, align: .right,
                  centred: true)
            card("⏎", "Booking HX4192", "Safari", in: NSRect(origin: Self.laidShelf, size: Self.cardSize), chosen: false, lit: true)
        }
    }

    private func page(booking typed: String) {
        let box = Self.booking
        sheet(box)
        let y = head("Harbor House", "Your table", in: box) + Grid.group
        let x = box.minX + Self.inset
        let seen = typed.count > 1
        bits([Bit(text: "Booking "), Bit(text: "HX", line: seen ? BarTheme.accent : nil), Bit(text: "4192")], at: NSPoint(x: x, y: y))
        bits([Bit(text: "Friday at eight, for four")], at: NSPoint(x: x, y: y + Self.leading))
    }

    private func story() {
        let last = run.scene.picture == .lastWord
        sheet(Self.tale)
        let start = NSPoint(x: Self.tale.minX + Self.inset + Grid.close, y: Self.tale.minY + Grid.column)
        func at(_ row: Int) -> NSPoint {
            NSPoint(x: start.x, y: start.y + Self.taleLeading * CGFloat(row))
        }
        let typed = run.typed
        let seen = !typed.isEmpty && !run.done
        let through = last && (run.done || typed == "station")
        func word(_ word: String, sought: Bool, wash: Bool) -> [Bit] {
            let count = sought ? typed.count : 0
            return [Bit(text: String(word.prefix(count)), wash: wash, line: sought && seen ? BarTheme.accent : nil),
                    Bit(text: String(word.dropFirst(count)), wash: wash)]
        }
        let first = bits([Bit(text: "We found the ")] + word("place", sought: !last, wash: last || run.done)
            + [Bit(text: " by accident, walking", wash: through)], at: at(0), role: .field)
        let second = bits([Bit(text: "back from the ", wash: through)] + word("station", sought: last, wash: through)
            + [Bit(text: ". It closes at ten, but")], at: at(1), role: .field)
        bits([Bit(text: "they will keep a table if you call before")], at: at(2), role: .field)
        bits([Bit(text: "noon. Ask for the one by the window.")], at: at(3), role: .field)
        if seen {
            let word = last ? second[1] : first[1]
            key("⏎", at: NSPoint(x: word.minX - Grid.hair, y: word.minY - KeySize.standard.height - Grid.tight), lit: run.step == 1)
        }
        if run.done {
            bar(.select, last ? "Copied" : "", app: "Safari", typing: !last)
        } else {
            bar(.select, typed, app: "Safari")
        }
    }
}
