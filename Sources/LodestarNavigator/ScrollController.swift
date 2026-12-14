import AppKit
import CoreGraphics
import LodestarCore
import LodestarEngine
import LodestarRecords
import LodestarShell
import LodestarWindows
import Stoic

package final class ScrollController {
    private let model: WindowModel
    private var panes: [ScrollAreas.Pane] = []
    private var windowFrame: CGRect = .zero
    private(set) var aimPoint: CGPoint?
    private(set) var aimLabel: String?
    private var pendingG = false
    private static let downSign: Int32 = -1
    private static let rightSign: Int32 = -1

    private(set) var appName = ""
    private(set) var appIcon: NSImage?
    package var observations: ObservationStore?
    var onAimed: (() -> Void)?
    private var began = ContinuousClock.now
    private var inSession = false
    private var keysPressed = 0
    private var pages = 0
    private var ends = 0
    private var aims = 0
    private var aimsLanded = 0
    private var aimsAway = 0
    var speed: CGFloat = 900
    static let fastMultiplier: CGFloat = 3
    private(set) var fast = false

    private var heldKeys: Set<String> = []
    private var lastKeyDown: [String: ContinuousClock.Instant] = [:]
    private var directionKeyCodes: [String: CGKeyCode] = [:]
    private var lastKeyStateCheck = ContinuousClock.now
    private var smoothTimer: DispatchSourceTimer?
    private var verticalRemainder: Double = 0
    private var horizontalRemainder: Double = 0

    package init(model: WindowModel) {
        self.model = model
    }

    private var discoveryGeneration = 0 {
        didSet { discoveryRetry?.cancel() }
    }

    private var discoveryRetry: Task<Void, Never>?
    static let discoveryInterval = Duration.milliseconds(250)
    static let discoveryLooks = Schedule.fixed(discoveryInterval).attempts(16)

    var onPanesDiscovered: (() -> Void)?

    package var latency: ((String, TimeInterval) -> Void)?

    var sink: ((_ dx: Int32, _ dy: Int32) -> Void)?

    enum Opening {
        case window(WindowModel.Window)
        case front(NSRunningApplication)
    }

    func opening() -> Opening? {
        if let focused = model.focusedWindowNow() {
            return .window(focused)
        }
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        return .front(front)
    }

    func start(_ opening: Opening) {
        panes = []
        aimPoint = nil
        aimLabel = nil
        pendingG = false
        began = ContinuousClock.now
        inSession = true
        keysPressed = 0
        pages = 0
        ends = 0
        aims = 0
        aimsLanded = 0
        aimsAway = 0
        discoveryGeneration += 1
        switch opening {
        case let .window(focused):
            appName = focused.appName
            appIcon = NSRunningApplication(processIdentifier: focused.pid)?.icon
            windowFrame = focused.frame
            discoverPanes(of: focused.element, began: ContinuousClock.now)
            warpToCurrent()
        case let .front(front):
            appName = front.localizedName ?? "App"
            appIcon = front.icon
            windowFrame = .zero
            retryDiscovery(generation: discoveryGeneration, began: ContinuousClock.now)
        }
    }

    private func retryDiscovery(generation: Int, began: ContinuousClock.Instant) {
        discoveryRetry = Task { @MainActor [weak self] in
            do { try await Ambient.sleep(for: Self.discoveryInterval) } catch { return }
            await recur(Self.discoveryLooks, label: "scroll.discovery") { _ in
                guard let self, self.discoveryGeneration == generation else { return .stop }
                guard let focused = self.model.focusedWindowNow() else { return .continue }
                self.appName = focused.appName
                self.appIcon = NSRunningApplication(processIdentifier: focused.pid)?.icon
                self.windowFrame = focused.frame
                self.discoverPanes(of: focused.element, began: began)
                self.onPanesDiscovered?()
                return .stop
            }
        }
    }

    private func discoverPanes(of element: AXUIElement, began: ContinuousClock.Instant) {
        let generation = discoveryGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found = ScrollAreas.panes(of: element)
                .sorted { $0.frame.width * $0.frame.height > $1.frame.width * $1.frame.height }
            if found.count > 6 {
                found = Array(found.prefix(6))
            }
            DispatchQueue.main.async {
                guard let self, self.discoveryGeneration == generation else { return }
                self.panes = found
                self.latency?("scroll-panes", began.secondsElapsed)
                self.onPanesDiscovered?()
            }
        }
    }

    func exit(reason: ScrollExit = .verb) {
        pendingG = false
        discoveryGeneration += 1
        cancelGlide()
        heldKeys.removeAll()
        stopSmoothTimer()
        guard inSession else { return }
        inSession = false
        let seconds = began.secondsElapsed
        Log.info("scroll", ["exit": reason.rawValue, "seconds": Int(seconds),
                            "keys": keysPressed, "pages": pages, "ends": ends,
                            "aims": aims, "landed": aimsLanded, "away": aimsAway])
        observations?.scrolled(app: appName, seconds: seconds, keys: keysPressed,
                               pages: pages, ends: ends, aims: aims,
                               aimsLanded: aimsLanded, aimsAway: aimsAway,
                               exit: reason.rawValue)
    }

    func noteAimOpened() {
        aims += 1
    }

    func directionKeyDown(_ key: String, fast: Bool = false) {
        cancelGlide()
        self.fast = fast
        if !heldKeys.contains(key) {
            keysPressed += 1
        }
        lastKeyDown[key] = ContinuousClock.now
        heldKeys.insert(key)
        if HotkeyEngine.traceTap {
            Log.info("smooth: down \(key) held=\(heldKeys.sorted())")
        }
        startSmoothTimerIfNeeded()
    }

    func directionKeyUp(_ key: String) {
        heldKeys.remove(key)
        if heldKeys.isEmpty {
            stopSmoothTimer()
        }
    }

    func shiftChanged(_ down: Bool) {
        fast = down
    }

    private func startSmoothTimerIfNeeded() {
        guard smoothTimer == nil else { return }
        verticalRemainder = 0
        horizontalRemainder = 0
        let codes = Keys.codes
        directionKeyCodes = [:]
        for key in ["h", "j", "k", "l"] {
            if let code = codes[key] {
                directionKeyCodes[key] = CGKeyCode(code)
            }
        }
        lastKeyStateCheck = ContinuousClock.now
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 1.0 / 120.0,
                       leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.smoothTick() }
        timer.resume()
        smoothTimer = timer
    }

    private func stopSmoothTimer() {
        smoothTimer?.cancel()
        smoothTimer = nil
    }

    private func smoothTick() {
        // An event tap can lose a key-up, so stop when the physical key reads up rather than scroll forever.
        // Only poll HID key state at ~10 Hz and only for keys held past the 0.8s grace window.
        if lastKeyStateCheck.secondsElapsed >= 0.1 {
            lastKeyStateCheck = ContinuousClock.now
            for key in heldKeys {
                guard lastKeyDown[key].map({ $0.secondsElapsed > 0.8 }) ?? true else { continue }
                if let code = directionKeyCodes[key] ?? Keys.code(for: key).map(CGKeyCode.init),
                   !CGEventSource.keyState(.hidSystemState, key: code)
                {
                    heldKeys.remove(key)
                }
            }
        }
        guard !heldKeys.isEmpty else {
            stopSmoothTimer()
            return
        }

        let perTick = Double(speed * (fast ? Self.fastMultiplier : 1)) / 120.0
        var vertical: Double = 0
        var horizontal: Double = 0
        if heldKeys.contains("j") {
            vertical += perTick
        }
        if heldKeys.contains("k") {
            vertical -= perTick
        }
        if heldKeys.contains("l") {
            horizontal += perTick
        }
        if heldKeys.contains("h") {
            horizontal -= perTick
        }

        verticalRemainder += vertical
        horizontalRemainder += horizontal
        let dy = Int32(verticalRemainder)
        let dx = Int32(horizontalRemainder)
        verticalRemainder -= Double(dy)
        horizontalRemainder -= Double(dx)
        if dy != 0 || dx != 0 {
            if HotkeyEngine.traceTap {
                Log.info("smooth: tick dy=\(dy) dx=\(dx) held=\(heldKeys.sorted())")
            }
            post(dx: Self.rightSign * dx, dy: Self.downSign * dy)
        }
    }

    private var aimedPane: ScrollAreas.Pane? {
        guard let aimPoint else { return panes.first }
        return panes.first { $0.frame.contains(aimPoint) }
    }

    private var currentPaneFrame: CGRect {
        if let pane = aimedPane {
            return pane.frame
        }
        if windowFrame.height > 10 {
            return windowFrame
        }
        if let screen = Screens.screen(containing: NSEvent.mouseLocation) ?? Screens.main {
            return screen.visibleFrame
        }
        return windowFrame
    }

    func page(down: Bool, fraction: CGFloat) {
        cancelGlide()
        pages += 1
        let pane = currentPaneFrame
        guard pane.isOnAScreensScale else { return }
        let distance = Int32(pane.height * fraction)
        postVertical(down ? distance : -distance)
    }

    func toEnd(bottom: Bool) {
        cancelGlide()
        ends += 1
        // The scrollbar write is AX into the app and runs off the tap: a wedged app would hold every key for the AX timeout.
        let expected = discoveryGeneration
        OffTap.run { [weak self] in
            guard let self, discoveryGeneration == expected else { return }
            // Synthetic wheel deltas past about 500 px are dropped or page-jump, so set the scrollbar directly when one exists.
            if let pane = aimedPane,
               ScrollAreas.jumpToEnd(pane.element, bottom: bottom)
            {
                return
            }
            let chunk: Int32 = bottom ? 800 : -800
            glideWork.append(onMain(every: .milliseconds(12), times: 150) { [weak self] in
                self?.postVertical(chunk)
            })
        }
    }

    func toSide(left: Bool) {
        cancelGlide()
        ends += 1
        let expected = discoveryGeneration
        OffTap.run { [weak self] in
            guard let self, discoveryGeneration == expected else { return }
            if let pane = aimedPane,
               ScrollAreas.jumpToSide(pane.element, left: left)
            {
                return
            }
            let chunk: Int32 = left ? -800 : 800
            glideWork.append(onMain(every: .milliseconds(12), times: 150) { [weak self] in
                self?.postHorizontal(chunk)
            })
        }
    }

    private var glideWork: [Task<Void, Never>] = []

    private func cancelGlide() {
        glideWork.forEach { $0.cancel() }
        glideWork.removeAll()
    }

    @discardableResult
    func tapG() -> Bool {
        if pendingG {
            pendingG = false
            toEnd(bottom: false)
            return true
        }
        pendingG = true
        return false
    }

    func cancelPendingG() {
        pendingG = false
    }

    func aimed(at point: CGPoint, label: String?) {
        cancelGlide()
        aimPoint = point
        aimLabel = label
        aimsLanded += 1
        let away = windowFrame.width > 0 && !windowFrame.contains(point)
        if away {
            aimsAway += 1
        }
        Log.info("scroll", ["aimed": true, "pane": aimedPane != nil, "away": away])
        defer { onAimed?() }
        guard sink == nil else { return }
        SystemEvents.warp(point)
    }

    private func warpToCurrent() {
        guard sink == nil else { return }
        let target = currentPaneFrame
        SystemEvents.warp(CGPoint(x: target.midX, y: target.midY))
    }

    private func postVertical(_ down: Int32) {
        post(dy: Self.downSign * down)
    }

    private func postHorizontal(_ right: Int32) {
        post(dx: Self.rightSign * right)
    }

    private func post(dx: Int32 = 0, dy: Int32 = 0) {
        if let sink {
            sink(dx, dy)
            return
        }
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                  wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        // Strip modifiers: apps read a shifted wheel event as horizontal scrolling.
        event.flags = event.flags.withoutModifiers
        SystemEvents.post(event, tap: .cghidEventTap)
    }
}
