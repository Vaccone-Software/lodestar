import AppKit
import LodestarShell
import LodestarWindows

/// Above .normal: activating an app raises all its windows over anything at the normal level.
final class FocusOutlineSurface {
    private let model: WindowModel
    private let layout: LayoutController
    var stack: () -> [CGWindowRecord] = { CGWindows.list(onScreenOnly: true) }

    private var panel: NSPanel?
    private let shape = CAShapeLayer()
    private var shownFrame: CGRect?
    private var tokens: [any NSObjectProtocol] = []
    private var refreshPending = false

    var outlined: CGRect? {
        shownFrame
    }

    init(model: WindowModel, layout: LayoutController) {
        self.model = model
        self.layout = layout
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification]
        {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshSoon()
            })
        }
    }

    func refreshSoon() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            refreshPending = false
            refresh()
        }
    }

    func refresh() {
        guard let focused = model.focusedWindow,
              let display = layout.display(of: focused.id),
              let placed = layout.placedFrame(of: focused.id) else { return hide() }
        let members = layout.members(on: display)
        guard members.count >= 2, FocusOutline.stands(focused.frame, at: placed), let frame = FocusOutline.frame(focused: focused, members: members,
                                                                                                                 placed: placed, stack: stack()) else { return hide() }
        show(frame)
    }

    private func show(_ frame: CGRect) {
        let panel = panel ?? makeWindow()
        let cocoa = NSRect(x: frame.minX, y: Screens.primaryHeight - frame.maxY,
                           width: frame.width, height: frame.height).integral
        if shownFrame != frame || !panel.isVisible {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.setFrame(cocoa, display: false)
            let inset = BarTheme.Outline.width / 2
            shape.frame = CGRect(origin: .zero, size: cocoa.size)
            shape.path = CGPath(roundedRect: shape.bounds.insetBy(dx: inset, dy: inset),
                                cornerWidth: BarTheme.Outline.corner, cornerHeight: BarTheme.Outline.corner,
                                transform: nil)
            CATransaction.commit()
        }
        shape.strokeColor = Ceramic.resolved(BarTheme.accent, in: panel.contentView)
        shownFrame = frame
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func hide() {
        shownFrame = nil
        panel?.orderOut(nil)
    }

    private func makeWindow() -> NSPanel {
        let panel = NSPanel(contentRect: BarTheme.unplaced, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        let root = NSView()
        root.wantsLayer = true
        shape.fillColor = nil
        shape.lineWidth = BarTheme.Outline.width
        root.layer?.addSublayer(shape)
        panel.contentView = root
        self.panel = panel
        return panel
    }
}
