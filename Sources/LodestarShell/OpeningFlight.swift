import AppKit

final class OpeningFlight {
    private final class Sky: NSView {
        override var isFlipped: Bool {
            true
        }
    }

    let panel = Ceramic.makePanel(level: .popUpMenu, takesKeys: false)
    private let sky = Sky()

    init(_ film: OpeningFilm, from stage: NSPanel) {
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

    func end() {
        panel.orderOut(nil)
        panel.contentView = nil
    }
}
