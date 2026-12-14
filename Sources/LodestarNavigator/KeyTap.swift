import CoreGraphics
import Foundation
import LodestarCore
import LodestarEngine
import LodestarShell

/// An active tap at the head of the session holds every keystroke on the Mac until its callback returns.
final class KeyTap {
    typealias Handler = (CGEventType, CGEvent) -> Unmanaged<CGEvent>?

    private let lock = NSLock()
    private var port: CFMachPort?
    private var loop: CFRunLoop?
    private var stopped = false
    private let quiet: KeyQuiet
    private let handle: Handler

    static let askDeadline: DispatchTimeInterval = .milliseconds(250)

    init(quiet: KeyQuiet, handle: @escaping Handler) {
        self.quiet = quiet
        self.handle = handle
    }

    func start(mask: CGEventMask) -> CFMachPort? {
        let ready = DispatchSemaphore(value: 0)
        let listener = KeyTapListener(quiet: quiet, handle: handle)
        let thread = Thread { [weak self] in
            defer { ready.signal() }
            let callback: CGEventTapCallBack = { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                return Unmanaged<KeyTapListener>.fromOpaque(refcon).takeUnretainedValue().heard(type, event)
            }
            guard let self, let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: Unmanaged.passUnretained(listener).toOpaque(),
            ) else { return }
            listener.port = tap
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
            let current = lock.withLock { () -> Bool in
                guard !self.stopped else { return false }
                self.port = tap
                self.loop = loop
                return true
            }
            guard current else {
                CFMachPortInvalidate(tap)
                return
            }
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
            withExtendedLifetime(listener) {}
        }
        thread.name = "lodestar.keys.tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        _ = ready.wait(timeout: .now() + 1)
        return lock.withLock { port }
    }

    func stop() {
        let (port, loop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer {
                self.port = nil
                self.loop = nil
                self.stopped = true
            }
            return (self.port, self.loop)
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop {
            CFRunLoopStop(loop)
        }
    }
}

/// Asking WindowServer whether the tap is alive is a synchronous round trip, so it is asked off main and main hears only news.
final class TapWatch {
    private let lock = NSLock()
    private var port: CFMachPort?
    private var seen: Date?
    private var reported: Bool??
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "lodestar.keys.watch", qos: .utility)
    private let probe: (CFMachPort) -> Bool

    init(probe: @escaping (CFMachPort) -> Bool = { CGEvent.tapIsEnabled(tap: $0) }) {
        self.probe = probe
    }

    func watch(_ port: CFMachPort?) {
        lock.withLock {
            self.port = port
            reported = nil
        }
    }

    var seenAlive: Date? {
        lock.withLock { seen }
    }

    func start(every: TimeInterval, now: @escaping () -> Date,
               news: @escaping (CFMachPort?, Bool?) -> Void)
    {
        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + every, repeating: every, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in
            guard let self, let (port, alive) = tick(now: now) else { return }
            DispatchQueue.main.async { news(port, alive) }
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func tick(now: () -> Date) -> (CFMachPort?, Bool?)? {
        let port = lock.withLock { self.port }
        let alive = port.map(probe)
        return lock.withLock { () -> (CFMachPort?, Bool?)? in
            guard self.port === port else { return nil }
            let previous = reported
            reported = .some(alive)
            if alive == true {
                seen = now()
                if previous == .some(true) {
                    return nil
                }
            }
            return (port, alive)
        }
    }
}

/// Confined to the tap's thread; the engine it reaches lives on main and is only called there, in arrival order.
final class KeyTapListener {
    var port: CFMachPort?
    private var gate = KeyGate()
    private let quiet: KeyQuiet
    private let handle: KeyTap.Handler
    private let main: DispatchQueue
    private let deadline: DispatchTimeInterval
    private let post: (CGEvent) -> Void
    private let lock = NSLock()
    private var owed = 0

    init(quiet: KeyQuiet, handle: @escaping KeyTap.Handler, main: DispatchQueue = .main,
         deadline: DispatchTimeInterval = KeyTap.askDeadline,
         post: @escaping (CGEvent) -> Void = { SystemEvents.post($0, tap: .cgSessionEventTap) })
    {
        self.quiet = quiet
        self.handle = handle
        self.main = main
        self.deadline = deadline
        self.post = post
    }

    func heard(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            tell(type, event)
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == KeyGate.replayMark {
            return Unmanaged.passUnretained(event)
        }
        let verdict = gate.verdict(type, flags: event.flags,
                                   keycode: event.getIntegerValueField(.keyboardEventKeycode),
                                   quiet: quiet.reading)
        if lock.withLock({ owed > 0 }) {
            queueBehind(type, event, asked: verdict == .ask)
            return nil
        }
        switch verdict {
        case .pass:
            tell(type, event)
            return Unmanaged.passUnretained(event)
        case .ask:
            return ask(type, event)
        }
    }

    private final class Asking {
        var answer: Unmanaged<CGEvent>?
        var answered = false
        var abandoned = false
        let done = DispatchSemaphore(value: 0)
    }

    private func ask(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let asking = Asking()
        let handle = handle
        main.async { [self] in
            let answer = handle(type, event)
            let late = lock.withLock { () -> Bool in
                asking.answer = answer
                asking.answered = true
                return asking.abandoned
            }
            guard late else {
                asking.done.signal()
                return
            }
            replay(answer?.takeUnretainedValue())
        }
        if asking.done.wait(timeout: .now() + deadline) == .success {
            return lock.withLock { asking.answer }
        }
        let answered = lock.withLock { () -> Unmanaged<CGEvent>?? in
            guard !asking.answered else { return .some(asking.answer) }
            asking.abandoned = true
            owed += 1
            return nil
        }
        if let answered {
            return answered
        }
        Log.error("hotkeys: main did not answer the tap in time, the key waits for it", ["type": type.rawValue])
        return nil
    }

    private func queueBehind(_ type: CGEventType, _ event: CGEvent, asked: Bool) {
        lock.withLock { owed += 1 }
        let copy = event.copy() ?? event
        let handle = handle
        main.async { [self] in
            let answer = handle(type, copy)
            if !asked, answer == nil, type == .keyDown || type == .keyUp {
                Log.error("hotkeys: the tap passed a key the engine would have kept", ["type": type.rawValue])
            }
            replay(asked ? answer?.takeUnretainedValue() : copy)
        }
    }

    private func replay(_ event: CGEvent?) {
        if let copy = event?.copy() {
            copy.setIntegerValueField(.eventSourceUserData, value: KeyGate.replayMark)
            post(copy)
        }
        lock.withLock { owed -= 1 }
    }

    private func tell(_ type: CGEventType, _ event: CGEvent) {
        let copy = event.copy() ?? event
        let handle = handle
        main.async {
            guard handle(type, copy) == nil, type == .keyDown || type == .keyUp else { return }
            Log.error("hotkeys: the tap passed a key the engine would have kept", ["type": type.rawValue])
        }
    }
}
