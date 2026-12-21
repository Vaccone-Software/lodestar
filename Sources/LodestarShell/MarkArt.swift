import AppKit
import LodestarCore

enum MarkArt {
    static func draw(in bounds: NSRect, size: CGFloat, color: NSColor, faces: [Mark.Face] = Mark.faces) {
        guard let tint = color.usingColorSpace(.sRGB) else { return }
        let accent = Mark.RGB(red: tint.redComponent, green: tint.greenComponent, blue: tint.blueComponent)
        for face in faces {
            let fill = Mark.fill(tone: face.tone, accent: accent)
            let path = NSBezierPath()
            for (index, point) in face.points.enumerated() {
                let corner = NSPoint(x: bounds.midX + point.x * size / 2, y: bounds.midY - point.y * size / 2)
                if index == 0 {
                    path.move(to: corner)
                } else {
                    path.line(to: corner)
                }
            }
            path.close()
            let paint = NSColor(srgbRed: fill.red, green: fill.green, blue: fill.blue, alpha: tint.alphaComponent)
            paint.setFill()
            path.fill()
        }
    }
}
