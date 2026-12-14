import AppKit
import LodestarCore

package final class LitMark: NSView {
    static let size: CGFloat = 44

    var lit: Double {
        didSet {
            let clamped = min(1, max(0, lit))
            if clamped != lit {
                lit = clamped; return
            }
            if Self.litCount(lit) != Self.litCount(oldValue) {
                needsDisplay = true
            }
        }
    }

    init(lit: Double) {
        self.lit = min(1, max(0, lit))
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.size),
            heightAnchor.constraint(equalToConstant: Self.size),
        ])
        setAccessibilityElement(false)
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override package var intrinsicContentSize: NSSize {
        NSSize(width: Self.size, height: Self.size)
    }

    package static func litCount(_ share: Double) -> Int {
        Int((min(1, max(0, share)) * Double(Mark.faces.count)).rounded())
    }

    static let order: [Int] = Mark.faces.indices.sorted { a, b in
        angle(Mark.faces[a]) < angle(Mark.faces[b])
    }

    private static func angle(_ face: Mark.Face) -> Double {
        let n = Double(face.points.count)
        let x = face.points.reduce(0) { $0 + $1.x } / n
        let y = face.points.reduce(0) { $0 + $1.y } / n
        let a = atan2(x, -y)
        return a < 0 ? a + 2 * .pi : a
    }

    static var stone: Mark.RGB {
        let look = BarTheme.palette
        return Tone.systemDark
            ? BarTheme.mark(look.quietInk).mixed(with: BarTheme.mark(look.pane), 0.42)
            : BarTheme.mark(look.side).mixed(with: BarTheme.mark(look.quietInk), 0.30)
    }

    static var accent: Mark.RGB {
        BarTheme.accentMark
    }

    override package func draw(_: NSRect) {
        let count = Self.litCount(lit)
        var litFaces = Set<Int>()
        for index in Self.order.prefix(count) {
            litFaces.insert(index)
        }
        let accent = Self.accent, stone = Self.stone
        let radius = bounds.width / 2 * 0.96
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        for (index, face) in Mark.faces.enumerated() {
            let fill = Mark.fill(tone: face.tone, accent: litFaces.contains(index) ? accent : stone)
            let color = NSColor(srgbRed: fill.red, green: fill.green, blue: fill.blue, alpha: 1)
            let path = NSBezierPath()
            for (i, point) in face.points.enumerated() {
                let p = NSPoint(x: center.x + point.x * radius, y: center.y - point.y * radius)
                if i == 0 {
                    path.move(to: p)
                } else {
                    path.line(to: p)
                }
            }
            path.close()
            color.setFill(); color.setStroke()
            path.lineWidth = 0.5
            path.lineJoinStyle = .round
            path.fill(); path.stroke()
        }
    }
}
