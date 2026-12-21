import AppKit

final class Reel {
    private struct Cue {
        let at: TimeInterval
        let passing: Bool
        let work: () -> Void
    }

    private static let step: TimeInterval = 1.0 / 240
    private static let longestFrame: TimeInterval = 0.05

    let calm: Bool
    private(set) var time: TimeInterval = 0
    private var cues: [Cue] = []
    private var moving: [ObjectIdentifier: Spring] = [:]

    init(calm: Bool) {
        self.calm = calm
    }

    func after(_ delay: TimeInterval, passing: Bool = false, _ work: @escaping () -> Void) {
        cues.append(Cue(at: time + delay, passing: passing, work: work))
    }

    func dropPassing() {
        cues.removeAll(where: \.passing)
    }

    func run(_ spring: Spring) {
        moving[ObjectIdentifier(spring)] = spring
    }

    func rest(_ spring: Spring) {
        moving[ObjectIdentifier(spring)] = nil
    }

    func advance(by seconds: TimeInterval) {
        let end = time + min(seconds, Self.longestFrame)
        var touched: [ObjectIdentifier: Spring] = [:]
        while time < end {
            let step = min(Self.step, end - time)
            time += step
            fire()
            for (id, spring) in moving {
                spring.move(by: step)
                touched[id] = spring
            }
        }
        for (id, spring) in touched {
            if moving[id] != nil, spring.isSettled {
                spring.settle()
                moving[id] = nil
            }
            spring.draw()
        }
    }

    private func fire() {
        let due = cues.filter { $0.at <= time }.sorted { $0.at < $1.at }
        guard !due.isEmpty else { return }
        cues.removeAll { $0.at <= time }
        due.forEach { $0.work() }
    }
}

final class Spring {
    struct Pull {
        let stiffness: CGFloat
        let damping: CGFloat

        init(_ stiffness: CGFloat, _ damping: CGFloat) {
            self.stiffness = stiffness
            self.damping = damping
        }

        static let firm = Pull(190, 24)
        static let flying = Pull(210, 25)
        static let landing = Pull(190, 22)
        static let dealt = Pull(150, 17)
        static let homeward = Pull(230, 30)
        static let leaving = Pull(200, 26)
        static let pointing = Pull(240, 16)
    }

    private(set) var at: [CGFloat]
    private(set) var to: [CGFloat]
    private var speed: [CGFloat]
    private var pull = Pull.firm
    private unowned let reel: Reel
    var onMove: ([CGFloat]) -> Void

    init(_ reel: Reel, _ start: [CGFloat], onMove: @escaping ([CGFloat]) -> Void) {
        self.reel = reel
        at = start
        to = start
        speed = start.map { _ in 0 }
        self.onMove = onMove
        onMove(start)
    }

    func go(_ target: [CGFloat], _ pull: Pull = .firm) {
        to = target
        self.pull = pull
        guard !reel.calm else {
            put(target)
            return
        }
        reel.run(self)
    }

    static func box(_ values: [CGFloat]) -> NSRect {
        let origin = values.prefix(2), size = values.dropFirst(2).prefix(2)
        return NSRect(x: origin.first ?? 0, y: origin.last ?? 0, width: max(0, size.first ?? 0), height: max(0, size.last ?? 0))
    }

    func put(_ values: [CGFloat]) {
        reel.rest(self)
        at = values
        to = values
        speed = values.map { _ in 0 }
        draw()
    }

    func kick(_ push: [CGFloat], _ pull: Pull) {
        guard !reel.calm else { return }
        speed = push
        self.pull = pull
        reel.run(self)
    }

    func move(by seconds: TimeInterval) {
        for index in at.indices {
            speed[index] += (-pull.stiffness * (at[index] - to[index]) - pull.damping * speed[index]) * seconds
            at[index] += speed[index] * seconds
        }
    }

    var isSettled: Bool {
        at.indices.allSatisfy { abs(at[$0] - to[$0]) < 0.002 * max(1, abs(to[$0]) / 10) && abs(speed[$0]) < 0.02 }
    }

    func settle() {
        at = to
        speed = to.map { _ in 0 }
    }

    func draw() {
        onMove(at)
    }
}

final class Piece: CALayer {
    final class Look {
        weak var view: NSView?
        var grain: CGFloat = 2

        var appearance: NSAppearance {
            view?.effectiveAppearance ?? NSApp.effectiveAppearance
        }

        var isNight: Bool {
            BarTheme.isNight(appearance)
        }
    }

    private let look: Look
    private var canvas: Canvas?
    private var paint: ((Canvas) -> Void)?
    var fill: NSColor? {
        didSet { recolour() }
    }

    init(_ look: Look, _ box: NSRect = .zero, fill: NSColor? = nil, radius: CGFloat = 0, clips: Bool = false) {
        self.look = look
        self.fill = fill
        super.init()
        anchorPoint = .zero
        place(box)
        cornerRadius = radius
        cornerCurve = .continuous
        masksToBounds = clips
        recolour()
    }

    override init(layer: Any) {
        look = (layer as? Piece)?.look ?? Look()
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override func action(forKey _: String) -> (any CAAction)? {
        nil
    }

    func place(_ box: NSRect) {
        bounds = NSRect(origin: .zero, size: NSSize(width: max(0, box.width), height: max(0, box.height)))
        position = box.origin
    }

    func dim(to share: CGFloat) {
        guard let fill else { return }
        backgroundColor = Ceramic.resolved(fill, in: look.view).copy(alpha: min(1, max(0, share)))
    }

    func scale(_ scale: CGFloat) {
        setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
    }

    func draw(grain: CGFloat? = nil, _ paint: @escaping (Canvas) -> Void) {
        self.paint = paint
        contentsScale = grain ?? look.grain
        repaint()
    }

    func sharpen(_ grain: CGFloat) {
        guard paint != nil, contentsScale != grain else { return }
        contentsScale = grain
        setNeedsDisplay()
    }

    private func repaint() {
        guard let paint else { return }
        let canvas = Canvas(size: bounds.size)
        canvas.appearance = look.appearance
        paint(canvas)
        self.canvas = canvas
        setNeedsDisplay()
    }

    private func recolour() {
        backgroundColor = fill.map { Ceramic.resolved($0, in: look.view) }
    }

    var onAppearance: () -> Void = {}

    func changeAppearance() {
        recolour()
        onAppearance()
        repaint()
        for case let piece as Piece in sublayers ?? [] {
            piece.changeAppearance()
        }
    }

    override func draw(in context: CGContext) {
        guard let canvas else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        look.appearance.performAsCurrentDrawingAppearance { canvas.draw(bounds) }
        NSGraphicsContext.restoreGraphicsState()
    }
}
