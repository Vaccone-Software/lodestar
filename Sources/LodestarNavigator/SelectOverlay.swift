import AppKit
import LodestarCore
import LodestarShell
import LodestarWindows

package final class SelectOverlay {
    package struct Chip: Equatable {
        package enum Style: Equatable {
            case match, best, target
            case tag(String)
        }

        let label: String
        let frames: [CGRect]
        var style: Style = .match
        var modifier = ""

        var legend: String {
            switch style {
            case .tag: label
            case .best: "⏎"
            case .match, .target: modifier + label.uppercased()
            }
        }

        var fix: String? {
            if case let .tag(word) = style {
                return word
            }
            return nil
        }

        package init(label: String, frames: [CGRect], style: Style = .match, modifier: String = "") {
            self.label = label
            self.frames = frames
            self.style = style
            self.modifier = modifier
        }
    }

    private let panel: NSPanel
    private let root = NSView()
    private let highlightHost = NSView()
    private let chipHost = NSView()
    private var decorations: [NSView] = []

    package init() {
        panel = Ceramic.makePanel(level: .statusBar, takesKeys: false)
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.contentView = root

        highlightHost.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(highlightHost)
        chipHost.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(chipHost)
        for host in [highlightHost, chipHost] {
            NSLayoutConstraint.activate([
                host.topAnchor.constraint(equalTo: root.topAnchor),
                host.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                host.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
        }
    }

    func showScanning(over windowFrame: CGRect) {
        clear()
        present(over: windowFrame)
    }

    static func narrowed(_ chips: [Chip], typed: String) -> [Chip] {
        guard !typed.isEmpty else { return chips }
        return chips.filter { $0.label.lowercased().hasPrefix(typed.lowercased()) }
    }

    private(set) var shownChips: [Chip] = []
    var drawnForTesting: Int {
        decorations.count
    }

    private var shownAnchor: [CGRect] = []
    private var shownFrame: CGRect = .null
    private var shownTyped: String?

    package func show(chips: [Chip], anchor: [CGRect], over windowFrame: CGRect, typed: String = "") {
        if panel.isVisible, chips == shownChips, anchor == shownAnchor,
           windowFrame == shownFrame, typed == shownTyped
        {
            Log.info("chips", ["count": chips.count, "ms": 0, "reused": true])
            return
        }
        let began = ContinuousClock.now
        defer {
            Log.info("chips", ["count": chips.count,
                               "ms": Int(began.secondsElapsed * 1000)])
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        defer {
            NSAnimationContext.endGrouping()
            CATransaction.commit()
        }
        clear()
        shownChips = chips
        shownAnchor = anchor
        shownFrame = windowFrame
        shownTyped = typed
        present(over: windowFrame)
        guard let primary = Screens.primary else { return }
        let primaryHeight = primary.frame.maxY
        let made = Self.compose(
            chips: chips, anchor: anchor, typed: typed, bounds: NSRect(origin: .zero, size: panel.frame.size),
            look: root,
            local: { quartz in
                NSRect(x: quartz.minX - panel.frame.minX, y: primaryHeight - quartz.maxY - panel.frame.minY,
                       width: quartz.width, height: quartz.height)
            },
        )
        for view in made.underlays {
            highlightHost.addSubview(view)
        }
        for view in made.marks {
            chipHost.addSubview(view)
        }
        decorations += made.underlays + made.marks
    }

    static func compose(chips: [Chip], anchor: [CGRect], typed: String, bounds: NSRect, look: NSView,
                        local appKitRect: (CGRect) -> NSRect) -> (underlays: [NSView], marks: [NSView])
    {
        var underlays: [NSView] = [], marks: [NSView] = []

        for rect in anchor {
            underlays.append(KeyMark.underline(under: appKitRect(rect), weight: KeyMark.heavyUnderline))
        }

        var placedTags: [NSRect] = []
        for chip in Self.narrowed(chips, typed: typed) {
            guard let first = chip.frames.first else { continue }
            let target = appKitRect(first)
            switch chip.style {
            case let .tag(word):
                let tag = KeyMark.tag(letter: chip.legend, word: word, typed: typed)
                let placed = Self.place(tag.frame.size, above: target, avoiding: placedTags, within: bounds)
                tag.frame.origin = placed.frame.origin
                if let x = placed.connectorX {
                    let line = NSView(frame: NSRect(x: x, y: target.maxY, width: 1,
                                                    height: max(0, placed.frame.minY - target.maxY)))
                    line.wantsLayer = true
                    line.layer?.backgroundColor = Ceramic.resolved(KeyMark.connector, in: look)
                    underlays.append(line)
                }
                placedTags.append(placed.frame)
                marks.append(tag)
                continue
            case .match, .best:
                let weight = chip.style == .best ? KeyMark.heavyUnderline : KeyMark.underline
                for rect in chip.frames {
                    underlays.append(KeyMark.underline(under: appKitRect(rect), weight: weight))
                }
            case .target:
                break
            }
            let key = KeyMark.key(chip.legend, typed: typed, lit: chip.style == .best)
            let width = key.frame.width, height = key.frame.height
            let x = min(max(target.minX - Grid.hair, 0), bounds.width - width)
            let raw = chip.style == .target ? target.maxY - height + Grid.tight : target.maxY + Grid.hair
            let y = min(max(raw, 0), bounds.height - height)
            key.frame.origin = NSPoint(x: x, y: y)
            marks.append(key)
        }
        return (underlays, marks)
    }

    static func place(_ size: NSSize, above target: NSRect, avoiding placed: [NSRect],
                      within bounds: NSRect) -> (frame: NSRect, connectorX: CGFloat?)
    {
        let gap = Grid.tight
        let x = min(max(target.minX - Grid.tight, bounds.minX), bounds.maxX - size.width)
        var frame = NSRect(x: x, y: target.maxY + gap, width: size.width, height: size.height)
        var steps = 0
        while steps < 4, placed.contains(where: { $0.insetBy(dx: -gap / 2, dy: -gap / 2).intersects(frame) }) {
            frame.origin.y += size.height + gap
            steps += 1
        }
        frame.origin.y = min(frame.origin.y, bounds.maxY - size.height)
        guard steps > 0 else { return (frame, nil) }
        var lineX = target.minX + Grid.close
        for other in placed.sorted(by: { $0.minX < $1.minX })
            where other.minY < frame.minY && other.maxY > target.maxY && other.minX <= lineX && other.maxX >= lineX
        {
            lineX = other.maxX + Grid.tight
        }
        lineX = min(lineX, max(target.minX + Grid.hair, target.maxX - Grid.hair))
        lineX = min(max(lineX, frame.minX + Grid.close), frame.maxX - Grid.close)
        return (frame, lineX.rounded())
    }

    func hold(spans: [CGRect], over windowFrame: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        clear()
        present(over: windowFrame)
        guard let primary = Screens.primary else { return }
        let primaryHeight = primary.frame.maxY
        for rect in spans {
            let appKit = NSRect(x: rect.minX - panel.frame.minX,
                                y: primaryHeight - rect.maxY - panel.frame.minY,
                                width: rect.width, height: rect.height)
            let line = KeyMark.underline(under: appKit, weight: KeyMark.heavyUnderline)
            highlightHost.addSubview(line)
            decorations.append(line)
        }
    }

    func hide() {
        clear()
        panel.orderOut(nil)
    }

    private func clear() {
        for view in decorations {
            view.removeFromSuperview()
        }
        decorations.removeAll()
        shownChips = []
        shownAnchor = []
        shownFrame = .null
        shownTyped = nil
    }

    private func present(over windowFrame: CGRect) {
        guard let primary = Screens.primary else { return }
        let primaryHeight = primary.frame.maxY
        let appKit = NSRect(x: windowFrame.minX,
                            y: primaryHeight - windowFrame.maxY,
                            width: windowFrame.width, height: windowFrame.height)
        if !panel.isVisible || panel.frame != appKit {
            panel.setFrame(appKit, display: true)
            panel.orderFrontRegardless()
        }
    }
}
