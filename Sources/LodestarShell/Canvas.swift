import AppKit
import LodestarCore

package class Canvas: NSView {
    package enum Stuff {
        case key
        case pane
        case star
        case lit

        var colours: (top: NSColor, side: NSColor) {
            switch self {
            case .key: (BarTheme.faceFill, BarTheme.sideFill)
            case .pane: (BarTheme.paneFill, BarTheme.sideFill)
            case .star: (BarTheme.slabFill, BarTheme.slabSideFill)
            case .lit: (BarTheme.accent, BarTheme.litSideFill)
            }
        }
    }

    package enum Align {
        case left
        case centre
        case right
    }

    private var marks: [() -> Void] = []

    override package var isFlipped: Bool {
        true
    }

    package init(size: NSSize) {
        super.init(frame: NSRect(origin: .zero, size: size))
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    package func clear() {
        marks = []
        subviews.forEach { $0.removeFromSuperview() }
        needsDisplay = true
    }

    package func mark(_ draw: @escaping () -> Void) {
        marks.append(draw)
        needsDisplay = true
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override package func draw(_: NSRect) {
        for mark in marks {
            mark()
        }
    }
}

package extension Canvas {
    private static let tightening: CGFloat = -1.2

    func well(_ rect: NSRect, radius: CGFloat = BarTheme.capRadius) {
        mark { BarTheme.drawWell(in: rect, cornerRadius: radius, focused: false) }
    }

    func outline(_ rect: NSRect, radius: CGFloat) {
        mark {
            let line = Corners.bezier(rect.insetBy(dx: 0.5, dy: 0.5), radius: radius)
            line.lineWidth = 1
            BarTheme.wellEdge.setStroke()
            line.stroke()
        }
    }

    func fill(_ rect: NSRect, _ color: NSColor, radius: CGFloat = 0) {
        mark {
            color.setFill()
            radius > 0 ? Corners.bezier(rect, radius: radius).fill() : rect.fill()
        }
    }

    func slab(_ rect: NSRect, _ stuff: Stuff = .key, radius: CGFloat = BarTheme.capRadius,
              side: CGFloat = Ceramic.Side.large, pressed: Bool = false)
    {
        let depth = pressed ? Ceramic.Side.pressed : side
        let face = pressed ? rect.offsetBy(dx: 0, dy: side - depth) : rect
        let paint = {
            let (top, under) = stuff.colours
            under.setFill()
            Corners.bezier(face.offsetBy(dx: 0, dy: depth), radius: radius).fill()
            top.setFill()
            Corners.bezier(face, radius: radius).fill()
            if stuff != .star {
                (stuff == .lit ? BarTheme.litRimFill : BarTheme.rimFill).setFill()
                NSBezierPath(cgPath: Ceramic.rimPath(in: face, radius: radius, flipped: true)).fill()
            }
            let line = Ceramic.Edge.line
            let edge = Corners.bezier(face.insetBy(dx: line / 2, dy: line / 2), radius: radius)
            edge.lineWidth = line
            BarTheme.hairline.setStroke()
            edge.stroke()
        }
        mark { [weak self] in
            stuff == .star ? self?.onSlab(paint) : paint()
        }
    }

    private func onSlab(_ paint: () -> Void) {
        Slab.inside(effectiveAppearance).performAsCurrentDrawingAppearance(paint)
    }

    func star(centre: NSPoint, size: CGFloat, onSlab: Bool = false) {
        mark { [weak self] in
            guard let self, let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.translateBy(x: centre.x, y: centre.y)
            context.scaleBy(x: 1, y: -1)
            let box = NSRect(x: -size / 2, y: -size / 2, width: size, height: size)
            let paint = { MarkArt.draw(in: box, size: size, color: BarTheme.accent) }
            onSlab ? self.onSlab(paint) : paint()
            context.restoreGState()
        }
    }

    func picture(_ image: NSImage, in rect: NSRect) {
        mark { image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
    }

    @discardableResult
    func glyph(_ glyph: Glyph, at point: NSPoint, size: CGFloat = BarTheme.inputGlyph) -> NSSize {
        let view = GlyphView(glyph, size: size)
        view.contentTintColor = BarTheme.ink
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = NSRect(origin: point, size: view.fittingSize)
        addSubview(view)
        return view.frame.size
    }

    private static func style(_ align: Align) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = align == .left ? .left : align == .centre ? .center : .right
        return style
    }

    private func laid(_ text: String, role: BarTheme.Role, color: NSColor, align: Align) -> NSAttributedString {
        var attributes = BarTheme.attributes(role, color: color, in: effectiveAppearance)
        attributes[.paragraphStyle] = Self.style(align)
        return NSAttributedString(string: text, attributes: attributes)
    }

    @discardableResult
    func words(_ text: String, in rect: NSRect, role: BarTheme.Role = .body, color: NSColor = BarTheme.ink,
               align: Align = .left, centred: Bool = false) -> CGFloat
    {
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let height = ceil(laid(text, role: role, color: color, align: align)
            .boundingRect(with: NSSize(width: rect.width, height: .greatestFiniteMagnitude), options: options).height)
        let y = centred ? rect.midY - height / 2 : rect.minY
        mark { [weak self] in
            self?.laid(text, role: role, color: color, align: align)
                .draw(with: NSRect(x: rect.minX, y: y, width: rect.width, height: height + Grid.hair), options: options)
        }
        return height
    }

    struct Snug: Equatable {
        var text: String
        var width: NSFont.Width
    }

    static func snug(_ text: String, role: BarTheme.Role, in room: CGFloat) -> Snug {
        func measure(_ text: String, _ width: NSFont.Width) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: role.font(night: true, width: width)]).width)
        }
        if let width = BarTheme.Role.narrowing.first(where: { measure(text, $0) <= room }) {
            return Snug(text: text, width: width)
        }
        var kept = text
        while !kept.isEmpty, measure(kept + "…", .condensed) > room {
            kept.removeLast()
        }
        return Snug(text: kept.trimmingCharacters(in: .whitespaces) + "…", width: .condensed)
    }

    func name(_ text: String, at point: NSPoint, room: CGFloat, role: BarTheme.Role, color: NSColor = BarTheme.ink) {
        let snug = Self.snug(text, role: role, in: room)
        mark { [weak self] in
            guard let self else { return }
            let font = role.font(night: BarTheme.isNight(effectiveAppearance), width: snug.width)
            (snug.text as NSString).draw(at: point, withAttributes: [.font: font, .foregroundColor: color])
        }
    }

    @discardableResult
    func line(_ text: String, at point: NSPoint, role: BarTheme.Role = .body, color: NSColor = BarTheme.ink) -> NSSize {
        let size = laid(text, role: role, color: color, align: .left).size()
        let room = NSSize(width: ceil(size.width) + Grid.hair, height: ceil(size.height))
        words(text, in: NSRect(origin: point, size: room), role: role, color: color)
        return room
    }

    @discardableResult
    func say(_ text: String, in rect: NSRect, as display: BarTheme.Display = .say, align: Align = .left) -> CGFloat {
        let text = Self.balanced(text, in: rect.width, font: display.font(night: BarTheme.isNight(effectiveAppearance)))
        func laid(_ night: Bool) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [
                .font: display.font(night: night), .kern: Self.tightening, .foregroundColor: BarTheme.ink,
                .paragraphStyle: Self.style(align),
            ])
        }
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin]
        let height = ceil(laid(BarTheme.isNight(effectiveAppearance))
            .boundingRect(with: NSSize(width: rect.width, height: .greatestFiniteMagnitude), options: options).height)
        mark { [weak self] in
            guard let self else { return }
            laid(BarTheme.isNight(effectiveAppearance))
                .draw(with: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: height + Grid.tight), options: options)
        }
        return height
    }

    static func balanced(_ text: String, in width: CGFloat, font: NSFont) -> String {
        func room(_ words: some Sequence<Substring>) -> CGFloat {
            (words.joined(separator: " ") as NSString).size(withAttributes: [.font: font, .kern: tightening]).width
        }
        let words = text.split(separator: " ")
        guard words.count > 2, room(words) > width else { return text }
        let splits = (1 ..< words.count).map { (at: $0, wide: max(room(words[..<$0]), room(words[$0...]))) }
        guard let best = splits.min(by: { $0.wide < $1.wide }), best.wide <= width else { return text }
        return words[..<best.at].joined(separator: " ") + "\n" + words[best.at...].joined(separator: " ")
    }

    @discardableResult
    func key(_ legend: String, at point: NSPoint, size: KeySize = .standard, lit: Bool = false, quiet: Bool = false,
             pressed: Bool = false) -> NSSize
    {
        let key = Key(legend, size: size, state: lit ? .lit : quiet ? .quiet : .resting, overContent: size == .standard)
        key.pressed = pressed
        key.translatesAutoresizingMaskIntoConstraints = true
        key.frame = NSRect(origin: point, size: key.frameSize)
        addSubview(key)
        return key.frame.size
    }

    @discardableResult
    func token(_ word: String, at point: NSPoint) -> NSSize {
        let width = BarTheme.width(of: word, in: .meta) + Grid.close * 2
        let size = NSSize(width: width, height: KeySize.standard.faceHeight)
        outline(NSRect(origin: point, size: size), radius: BarTheme.controlRadius)
        words(word, in: NSRect(origin: point, size: size), role: .meta, color: BarTheme.secondaryColor,
              align: .centre, centred: true)
        return NSSize(width: width, height: KeySize.standard.height)
    }
}
