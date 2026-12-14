import AppKit
import LodestarCore
import Stoic
import StoicTime

extension Notification.Name {
    static let handKey = Notification.Name("LodestarHandKey")
}

package enum Attention {
    private(set) static var lastKey = Date.distantPast

    package static func key(at now: Date = Moment.now.date) {
        lastKey = now
        if Recess.recededCount > 0 {
            NotificationCenter.default.post(name: .handKey, object: nil)
        }
    }
}

package final class Recess {
    private(set) static var recededCount = 0

    private(set) var receded = false {
        didSet {
            guard receded != oldValue else { return }
            Recess.recededCount += receded ? 1 : -1
        }
    }

    package var onChange: (() -> Void)?
    package var mayRecede: () -> Bool = { true }
    package var wakesOnKey: () -> Bool = { true }
    var idle: TimeInterval = Receding.idleSeconds
    var now: () -> Date = Date.init
    var after: (_ seconds: TimeInterval, _ work: @escaping () -> Void) -> () -> Void = Recess.timer

    private static func timer(_ seconds: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
        let fire = Timer(timeInterval: max(0.01, seconds), repeats: false) { _ in work() }
        fire.tolerance = min(1, seconds / 10)
        RunLoop.main.add(fire, forMode: .common)
        return { fire.invalidate() }
    }

    private var cancel: (() -> Void)?
    private var standing = false
    private var touchedAt = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    package init() {
        observers.append(NotificationCenter.default.addObserver(
            forName: .eyeComfortDidChange, object: nil, queue: .main,
        ) { [weak self] _ in self?.settingsChanged() })
        observers.append(NotificationCenter.default.addObserver(
            forName: .handKey, object: nil, queue: .main,
        ) { [weak self] _ in self?.handKeyed() })
    }

    deinit {
        cancel?()
        if receded {
            Recess.recededCount -= 1
        }
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private var allowed: Bool {
        EyeComfortState.shared.enabled && !Accessibility.increaseContrast()
    }

    package func touch() {
        standing = true
        touchedAt = now()
        let wasReceded = receded
        restore()
        if wasReceded || cancel == nil {
            arm(after: idle)
        }
    }

    package func recedeAtOnce() {
        standing = true
        disarm()
        guard allowed, mayRecede(), !receded else { return }
        receded = true
        onChange?()
    }

    func handKeyed() {
        guard standing, wakesOnKey() else { return }
        touch()
    }

    package func stop() {
        standing = false
        disarm()
        restore()
    }

    private func restore() {
        guard receded else { return }
        receded = false
        onChange?()
    }

    private func arm(after seconds: TimeInterval) {
        disarm()
        guard standing, allowed else { return }
        cancel = after(seconds) { [weak self] in self?.idled() }
    }

    private func disarm() {
        cancel?()
        cancel = nil
    }

    func idled() {
        cancel = nil
        guard standing, allowed, mayRecede(), !receded else { return }
        let last = max(touchedAt, Attention.lastKey)
        let waited = now().timeIntervalSince(last)
        if waited < idle - 0.001 {
            arm(after: idle - waited)
            return
        }
        receded = true
        onChange?()
    }

    private func settingsChanged() {
        if !allowed {
            disarm()
            restore()
        } else if standing, cancel == nil, !receded {
            arm(after: idle)
        }
    }

    package var ink: NSColor {
        NSColor(name: nil) { [weak self] appearance in
            let look = BarTheme.steps(for: appearance)
            guard let self, receded, allowed else { return look.ink.color }
            return Receding.inks(of: look).ink.color
        }
    }

    package var quietInk: NSColor {
        NSColor(name: nil) { [weak self] appearance in
            let look = BarTheme.steps(for: appearance)
            if Accessibility.increaseContrast() {
                return look.ink.color
            }
            guard let self, receded, allowed else { return look.quietInk.color }
            return Receding.inks(of: look).quietInk.color
        }
    }
}

package final class RecessHover: NSObject {
    private let recess: Recess

    package init(_ view: NSView, recess: Recess) {
        self.recess = recess
        super.init()
        view.addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil,
        ))
    }

    @objc func mouseEntered(with _: NSEvent) {
        recess.touch()
    }

    @objc func mouseMoved(with _: NSEvent) {
        recess.touch()
    }
}

package extension NSView {
    func redrawAll() {
        needsDisplay = true
        for sub in subviews {
            sub.redrawAll()
        }
    }
}
