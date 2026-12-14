import AppKit
import LodestarShell
import LodestarWindows

package protocol EditorMarksDrawing: AnyObject {
    func show(_ rects: [CGRect], over window: CGRect)
    func hide()
}

package final class EditorMarks: EditorMarksDrawing {
    private let panel: NSPanel
    private let canvas = Canvas()
    private(set) var shown: [CGRect] = []

    package init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = canvas
    }

    package func show(_ rects: [CGRect], over window: CGRect) {
        guard !rects.isEmpty, let primary = Screens.primary else { hide(); return }
        if panel.isVisible, rects == shown, canvas.window == panel, panel.frame == appKit(window, primary) {
            return
        }
        shown = rects
        let frame = appKit(window, primary)
        panel.setFrame(frame, display: false)
        canvas.lines = rects.map { rect in
            let y = primary.frame.maxY - rect.maxY - frame.minY + Grid.hair
            return (x: rect.minX - frame.minX, width: rect.width, y: y)
        }
        canvas.needsDisplay = true
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    package func hide() {
        guard panel.isVisible || !shown.isEmpty else { return }
        shown = []
        panel.orderOut(nil)
    }

    private func appKit(_ quartz: CGRect, _ primary: Screens.Screen) -> NSRect {
        NSRect(x: quartz.minX, y: primary.frame.maxY - quartz.maxY, width: quartz.width, height: quartz.height)
    }

    private final class Canvas: NSView {
        var lines: [(x: CGFloat, width: CGFloat, y: CGFloat)] = []
        override var isOpaque: Bool {
            false
        }

        override func draw(_: NSRect) {
            BarTheme.accent.setStroke()
            for line in lines {
                let path = NSBezierPath()
                path.lineWidth = KeyMark.underline
                path.lineCapStyle = .round
                path.move(to: NSPoint(x: line.x + 1, y: line.y))
                path.line(to: NSPoint(x: line.x + line.width - 1, y: line.y))
                path.stroke()
            }
        }
    }
}
