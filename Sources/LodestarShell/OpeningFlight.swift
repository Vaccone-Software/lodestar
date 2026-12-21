import AppKit
import LodestarCore
import LodestarWindows

final class OpeningFlight {
    private final class Sky: NSView {
        override var isFlipped: Bool {
            true
        }
    }

    let panel = Ceramic.makePanel(level: .popUpMenu, takesKeys: false)
    private let sky = Sky()

    init(_ film: OpeningFilm, from stage: NSWindow) {
        panel.styleMask = [.borderless, .nonactivatingPanel]
        panel.collectionBehavior = stage.collectionBehavior
        panel.ignoresMouseEvents = true
        panel.setFrame(stage.frame, display: false)
        sky.frame = NSRect(origin: .zero, size: stage.frame.size)
        panel.contentView = sky
        sky.addSubview(film)
        panel.orderFrontRegardless()
    }

    func hang(_ words: String) -> NSView {
        let label = BarTheme.label(words, role: .title)
        let size = label.fittingSize
        let height = ceil(size.height) + Grid.group * 2
        let sign = SoftShadow.object(radius: height / 2)
        sign.frame = NSRect(x: 0, y: 0, width: ceil(size.width) + Grid.section * 2, height: height)
        Ceramic.installPane(in: sign, cornerRadius: sign.radius)
        label.frame = NSRect(x: Grid.section, y: Grid.group, width: ceil(size.width), height: ceil(size.height))
        sign.addSubview(label)
        Ceramic.frontEdges(in: sign)
        sky.addSubview(sign)
        return sign
    }

    private static let fades: TimeInterval = 0.5
    private var film: OpeningFilm?
    private var link: CADisplayLink?
    private var faded: TimeInterval = 0
    private var last: TimeInterval?

    func fade(_ film: OpeningFilm) {
        self.film = film
        film.depart()
        guard !TestRun.active else { return }
        link = film.displayLink(target: self, selector: #selector(frame(_:)))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func frame(_ link: CADisplayLink) {
        let seconds = link.timestamp - (last ?? link.timestamp)
        last = link.timestamp
        advance(by: seconds)
    }

    func advance(by seconds: TimeInterval) {
        film?.advance(by: seconds)
        faded += seconds
        if faded >= Self.fades {
            end()
        }
    }

    func end() {
        link?.invalidate()
        link = nil
        film = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }
}
