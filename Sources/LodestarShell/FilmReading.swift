import AppKit
import LodestarCore

final class ScrollDoor: FilmDoor {
    private let page: FilmPage
    private var warned = false

    init(film: OpeningFilm) {
        page = FilmPage(film.look, reel: film.reel)
        super.init(film: film, name: "Scroll", key: "`")
    }

    override var labels: [String: Label] {
        ["j": Self.name("Down"), "k": Self.name("Up"), "h": Self.name("Left"), "l": Self.name("Right"), "shift": Self.name("Faster"),
         "d": Self.name("Half page", "down"), "u": Self.name("Half page", "up"), "g": Self.name("Top,", "twice"), "0": Self.name("Left edge"),
         "4": Self.name("Right edge"), "/": Self.name("Choose", "where")]
    }

    override func open(_ beat: Opening.Beat) {
        switch beat {
        case .glide:
            arrive([(page.window, OpeningFilm.full)]) {}
            film.lasts(0.95)
        case .search: film.keys.teach("g", .name("Top"))
        default: break
        }
    }

    override func show(_ run: OpeningRun) {
        super.show(run)
        page.scroll(to: run.scrolled)
        if run.scene.beat == .glide, run.hasTravelled, run.moving != 0, !warned {
            warned = true
            film.speak("Let go and it stops.")
        }
    }

    override func play(_ beat: Opening.Beat) {
        switch beat {
        case .glide:
            film.keys.teach("j", .name("Down"))
            film.keys.teach("k", .name("Up"))
            film.speak("K goes back up.")
            film.lasts(1.3)
        case .jump:
            film.keys.teach("d", .name("Half page"))
            film.lasts(0.9)
        case .top: film.lasts(1)
        case .search:
            raisePill(.scroll)
            film.lasts(0.4)
        case .spell:
            type("trains")
            film.lasts(0.6)
        case .reach:
            fold()
            page.aim()
            film.speak("Now J and K scroll this list.")
            film.lasts(2)
        default: break
        }
    }

    override func wrote() {
        clearFound()
        guard !typed.isEmpty else { return }
        let box = page.place(first: typed.count)
        underline(box)
        if typed == FilmPage.sought.lowercased() {
            film.stampTag("⏎", from: "return", to: CGPoint(x: box.maxX + Grid.close, y: box.minY - OpeningFilm.tag.height + Grid.tight), lit: true)
        }
    }

    override func fold() {
        super.fold()
        guard film.isEnding else { return }
        film.home(page.window, to: key)
    }
}

final class FilmPage {
    static let sought = "Trains"
    private static let list: CGFloat = 250
    private static let row: CGFloat = 46
    private static let top: CGFloat = 60
    private static let edge: CGFloat = 64
    private static let long = NSSize(width: 1040, height: 1480)
    private static let photo = NSSize(width: 912, height: 230)
    private static let leading: CGFloat = 36
    private static let places = ["Places", "Food", "Trains", "Weather", "Letters", "Maps", "Walks", "Notes", "Photos", "Music", "Books", "Markets", "Boats"]
    private static let listMoves: CGFloat = 92

    let window: FilmWindow
    private let look: Piece.Look
    private let list: Piece
    private let names: Piece
    private var text: Spring!
    private var rolled: Spring!

    init(_ look: Piece.Look, reel: Reel) {
        self.look = look
        let size = FilmMail.size
        window = FilmWindow(look, reel: reel, from: NSRect(origin: .zero, size: size), corner: OpeningFilm.windowCorner, size: size,
                            fill: BarTheme.desk(\.window))
        let article = Piece(look, NSRect(x: Self.list, y: 0, width: Self.long.width, height: Self.long.height))
        list = Piece(look, NSRect(x: 0, y: 0, width: Self.list, height: size.height), fill: BarTheme.desk(\.sidebar), clips: true)
        names = Piece(look, NSRect(x: 0, y: 0, width: Self.list, height: Self.top + Self.row * CGFloat(Self.places.count)))
        let cover = Piece(look, NSRect(x: 0, y: 0, width: Self.list, height: Self.top - Grid.close), fill: BarTheme.desk(\.sidebar))
        window.content.addSublayer(article)
        window.content.addSublayer(list)
        list.addSublayer(names)
        list.addSublayer(cover)
        window.content.addSublayer(FilmLights.piece(look))
        article.draw(Self.article)
        names.draw { canvas in
            for (index, name) in Self.places.enumerated() {
                canvas.line(name, at: NSPoint(x: Grid.margin, y: Self.top + CGFloat(index) * Self.row), role: .title, color: BarTheme.desk(\.ink))
            }
        }
        text = Spring(reel, [0]) { [weak article] in article?.position = CGPoint(x: Self.list, y: -$0[0]) }
        rolled = Spring(reel, [0]) { [weak names] in names?.position = CGPoint(x: 0, y: -$0[0]) }
    }

    private static func article(on canvas: Canvas) {
        let ink = BarTheme.desk(\.ink)
        var y = top - Grid.close
        func title(_ text: String) {
            canvas.line(text, at: NSPoint(x: edge, y: y), role: .largeFigure, color: ink)
            y += leading + Grid.part
        }
        func lines(_ text: [String]) {
            for line in text {
                canvas.line(line, at: NSPoint(x: edge, y: y), role: .title, color: ink)
                y += leading
            }
            y += Grid.section
        }
        title("A weekend by the harbor")
        lines(["The first train leaves at eight, and it is the one to take. You are there by ten,",
               "before the boats come in, and the whole front is still quiet."])
        harbor(on: canvas, in: NSRect(origin: NSPoint(x: edge, y: y), size: photo))
        y += photo.height + Grid.margin
        lines(["Walk along the water first. The path starts behind the old customs house and",
               "goes all the way to the lighthouse. It takes an hour if you stop to look."])
        title("Where to eat")
        lines(["Harbor House has the window tables, so call before noon. The bakery on the",
               "corner sells out by eleven. For something quick, the stand on the pier is open",
               "all day, and there is always a bench free at the far end.",
               "On Saturday there is a market in the square. Bring cash and a bag."])
        title("Where to stay")
        lines(["The rooms above the bookshop look straight out to sea. Ask for the top floor.",
               "There are only four of them, and they go early in the summer."])
        title("The way home")
        lines(["The last train is at nine. Sit on the left side and you can watch the lights",
               "come on along the coast. It is worth being tired for.",
               "If you miss it, there is a bus at ten that stops everywhere."])
    }

    private static let sun: CGFloat = 62
    private static let sunFrom = NSSize(width: 186, height: 43)
    private static let sailWide: CGFloat = 0.62
    private static let hullBack: CGFloat = 0.3
    private static let sea: CGFloat = 0.62
    private static let sail: CGFloat = 84

    private static func harbor(on canvas: Canvas, in box: NSRect) {
        canvas.fill(box, BarTheme.desk(\.chosen), radius: BarTheme.controlRadius)
        canvas.fill(NSRect(x: box.maxX - sunFrom.width, y: box.minY + sunFrom.height, width: sun, height: sun), BarTheme.accent, radius: sun / 2)
        let water = NSRect(x: box.minX, y: box.minY + box.height * sea, width: box.width, height: box.height * (1 - sea))
        canvas.fill(water, BarTheme.desk(\.button), radius: BarTheme.controlRadius)
        for (index, x) in [0.16, 0.3, 0.52].enumerated() {
            let tall = sail * (1 - CGFloat(index) * 0.22), foot = NSPoint(x: box.minX + box.width * x, y: water.minY + Grid.group)
            canvas.mark {
                BarTheme.desk(\.window).setFill()
                let sheet = NSBezierPath()
                sheet.move(to: NSPoint(x: foot.x, y: foot.y - tall))
                sheet.line(to: NSPoint(x: foot.x + tall * sailWide, y: foot.y - Grid.close))
                sheet.line(to: NSPoint(x: foot.x, y: foot.y - Grid.close))
                sheet.close()
                sheet.fill()
            }
            canvas.fill(NSRect(x: foot.x - tall * hullBack, y: foot.y - Grid.hair, width: tall, height: Grid.close), BarTheme.desk(\.quietInk),
                        radius: Grid.tight)
        }
    }

    func scroll(to depth: CGFloat) {
        guard text.to[0] != depth else { return }
        text.go([depth], Spring.Pull(260, 32))
    }

    func aim() {
        list.fill = BarTheme.desk(\.chosen)
        rolled.go([Self.listMoves], Spring.Pull(60, 15))
    }

    func place(first count: Int) -> NSRect {
        let index = CGFloat(Self.places.firstIndex(of: Self.sought) ?? 0)
        let width = BarTheme.width(of: String(Self.sought.prefix(count)), in: .title, night: look.isNight)
        return NSRect(x: window.box.to[0] + Grid.margin, y: window.box.to[1] + Self.top + index * Self.row + Grid.section, width: width,
                      height: FilmMail.under)
    }
}

final class SelectDoor: FilmDoor {
    private let tale: FilmTale

    init(film: OpeningFilm) {
        tale = FilmTale(film.look, reel: film.reel)
        super.init(film: film, name: "Select", key: "/")
    }

    override var labels: [String: Label] {
        Self.plain("abcdefghijklmnopqrstuvwxyz").merging([
            "return": Self.name("Start,", "then copy"), "option": Self.name("Another", "match"), "delete": Self.name("Go back"),
            "command": Self.name("One word,", "with C"),
        ]) { $1 }
    }

    override func open(_ beat: Opening.Beat) {
        guard beat == .first else { return }
        arrive([(tale.window, FilmTale.box)], zoom: FilmTale.zoom) { [weak self] in self?.raisePill(.select) }
        film.lasts(1.05)
    }

    override func play(_ beat: Opening.Beat) {
        switch beat {
        case .first:
            type("place")
            film.lasts(0.5)
        case .last:
            type("station")
            film.lasts(0.5)
        case .from:
            clearFound()
            tale.sweep(whole: false)
            emptyPill()
            film.lasts(0.7)
        case .through:
            clearFound()
            dropPill()
            tale.sweep(whole: true)
            film.reel.after(film.reel.calm ? 0 : 0.45) { [weak self] in self?.keep() }
            film.speak("Copied. Keep has it too.")
            film.lasts(2)
        default: break
        }
    }

    override func wrote() {
        clearFound()
        guard !typed.isEmpty else { return }
        let word = "place".hasPrefix(typed) ? "place" : "station"
        let box = tale.word(word, first: typed.count)
        underline(box)
        if typed == word {
            film.stampTag("⏎", from: "return", to: CGPoint(x: box.minX - Grid.hair, y: box.minY - FilmTale.over), lit: true)
        }
    }

    private static let cardSize = NSSize(width: 300, height: 150)
    private static let lift: CGFloat = 0.6
    private static let cardFoot: CGFloat = 112

    private func keep() {
        let size = Self.cardSize, box = FilmTale.box
        let stamp = FilmStamp(film.look, reel: film.reel, size: NSSize(width: size.width, height: size.height + Ceramic.Side.stage),
                              centre: CGPoint(x: box.midX, y: box.midY - size.height / 2), scale: Self.lift)
        { canvas in
            canvas.slab(NSRect(origin: .zero, size: size), .star, radius: BarTheme.surfaceRadius, side: Ceramic.Side.stage)
            canvas.words("place by accident, walking back from the station", in: NSRect(origin: .zero, size: size).insetBy(dx: Grid.section, dy: Grid.section),
                         role: .title, color: BarTheme.slabInk)
        }
        film.above.addSublayer(stamp.piece)
        stamp.go(CGPoint(x: box.midX, y: box.maxY - Self.cardFoot), 1, .landing)
        film.reel.after(film.reel.calm ? 0.1 : 0.75) { [film] in
            let key = film.spot("v")
            stamp.go(CGPoint(x: key.midX, y: key.midY), 0, .homeward)
            film.reel.after(0.3) {
                film.keys.teach("v", .name("Keep"))
                film.keys.push("v")
                stamp.piece.removeFromSuperlayer()
            }
        }
    }

    override func fold() {
        super.fold()
        film.home(tale.window, to: key)
    }
}

final class FilmTale {
    static let box = NSRect(x: 255, y: 24, width: 960, height: 494)
    static let over: CGFloat = 74
    static let zoom: CGFloat = 1.4
    private static let size = NSSize(width: box.width / zoom, height: box.height / zoom)
    private static let edge: CGFloat = 56
    private static let top: CGFloat = 64
    private static let leading: CGFloat = 58
    private static let tall: CGFloat = 30
    private static let lines = [["We found the ", "place", " by accident, walking"], ["back from the ", "station", ". It closes at ten, but"],
                                ["they keep a table if you call before"], ["noon. Ask for the one by the window."]]

    let window: FilmWindow
    private let look: Piece.Look
    private var washes: [Spring] = []

    init(_ look: Piece.Look, reel: Reel) {
        self.look = look
        window = FilmWindow(look, reel: reel, from: NSRect(origin: .zero, size: Self.size), corner: OpeningFilm.windowCorner, size: Self.size,
                            fill: BarTheme.desk(\.window))
        for row in 0 ..< 2 {
            let wash = Piece(look, fill: BarTheme.litWash, radius: Grid.tight)
            window.content.addSublayer(wash)
            let from = Self.edge + (row == 0 ? wide(Self.lines[0][0]) : 0) - Grid.hair
            let y = Self.top + CGFloat(row) * Self.leading - Grid.hair
            washes.append(Spring(reel, [0]) { [weak wash] in wash?.place(NSRect(x: from, y: y, width: $0[0], height: Self.tall + Grid.tight)) })
        }
        let text = Piece(look, NSRect(origin: .zero, size: Self.size))
        text.draw(grain: look.grain * Self.zoom) { canvas in
            for (row, line) in Self.lines.enumerated() {
                canvas.line(line.joined(), at: NSPoint(x: Self.edge, y: Self.top + CGFloat(row) * Self.leading), role: .field, color: BarTheme.desk(\.ink))
            }
        }
        window.content.addSublayer(text)
        window.content.addSublayer(FilmLights.piece(look))
    }

    private func wide(_ text: String) -> CGFloat {
        text.isEmpty ? 0 : BarTheme.width(of: text, in: .field, night: look.isNight)
    }

    func sweep(whole: Bool) {
        let first = Self.lines[0], second = Self.lines[1]
        guard whole else {
            washes[0].go([wide(first[1]) + Grid.tight], Spring.Pull(220, 28))
            return
        }
        washes[0].go([wide(first[1] + first[2]) + Grid.tight], Spring.Pull(140, 24))
        washes[1].go([wide(second[0] + second[1]) + Grid.tight], Spring.Pull(110, 22))
    }

    func word(_ word: String, first count: Int) -> NSRect {
        let row = word == "place" ? 0 : 1
        let x = Self.edge + wide(Self.lines[row][0]), y = Self.top + CGFloat(row) * Self.leading + Self.tall
        return NSRect(x: Self.box.minX + x * Self.zoom, y: Self.box.minY + y * Self.zoom, width: wide(String(word.prefix(count))) * Self.zoom,
                      height: FilmMail.under)
    }
}
