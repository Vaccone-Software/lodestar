import CoreGraphics
import Foundation
import LodestarCore

/// An active tap at the head of the session holds every keystroke on the Mac until its callback returns.
final class KeyTap {
    typealias Handler = (CGEventType, CGEvent) -> Unmanaged<CGEvent>?

    private let lock = NSLock()
    private var port: CFMachPort?
    private var loop: CFRunLoop?
    private var stopped = false
    private let quiet: KeyQuiet
    private let handle: Handler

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

/// Confined to the tap's thread; the engine it reaches lives on main and is only called there, in arrival order.
private final class KeyTapListener {
    var port: CFMachPort?
    private var gate = KeyGate()
    private let quiet: KeyQuiet
    private let handle: KeyTap.Handler

    init(quiet: KeyQuiet, handle: @escaping KeyTap.Handler) {
        self.quiet = quiet
        self.handle = handle
    }

    func heard(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            tell(type, event)
            return Unmanaged.passUnretained(event)
        }
        let verdict = gate.verdict(type, flags: event.flags,
                                   keycode: event.getIntegerValueField(.keyboardEventKeycode),
                                   quiet: quiet.reading)
        switch verdict {
        case .pass:
            tell(type, event)
            return Unmanaged.passUnretained(event)
        case .ask:
            var answer: Unmanaged<CGEvent>?
            DispatchQueue.main.sync { answer = handle(type, event) }
            return answer
        }
    }

    private func tell(_ type: CGEventType, _ event: CGEvent) {
        let copy = event.copy() ?? event
        let handle = handle
        DispatchQueue.main.async {
            guard handle(type, copy) == nil, type == .keyDown || type == .keyUp else { return }
            Log.error("hotkeys: the tap passed a key the engine would have kept", ["type": type.rawValue])
        }
    }
}
