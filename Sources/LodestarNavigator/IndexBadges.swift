import AppKit
import LodestarShell
import LodestarWindows

package final class IndexBadges {
    private var panels: [NSPanel] = []
    private(set) var showing = 0

    package init() {}

    var pooled: Int {
        panels.count
    }

    package func show(_ items: [(index: Int, frame: CGRect)]) {
        hide()
        guard let primary = Screens.primary else { return }
        let primaryHeight = primary.frame.maxY

        for item in items.prefix(10) {
            let key = KeyMark.peek("\(item.index)")
            let margin = Grid.group
            let size = NSSize(width: key.frame.width + margin * 2, height: key.frame.height + margin * 2)
            let origin = NSPoint(
                x: (item.frame.midX - size.width / 2).rounded(),
                y: (primaryHeight - item.frame.midY - size.height / 2).rounded(),
            )
            let panel = showing < panels.count ? panels[showing] : makePanel()
            let root = NSView()
            panel.contentView = root
            key.frame.origin = NSPoint(x: margin, y: margin)
            root.addSubview(key)

            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            panel.orderFrontRegardless()
            showing += 1
        }
    }

    private func makePanel() -> NSPanel {
        let panel = Ceramic.makePanel(level: .statusBar, takesKeys: false)
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panels.append(panel)
        return panel
    }

    func hide() {
        for panel in panels.prefix(showing) {
            panel.orderOut(nil)
        }
        showing = 0
    }
}
