import CoreGraphics
import Foundation
import LodestarConfig
import LodestarCore

package final class MouseScrollTap {
    private let lock = NSLock()
    private var reports = MouseScroll.Reports()
    private var devices: Set<String> = []
    private var pids: Set<Int64> = []
    private struct Seen<ID: Equatable> {
        let id: ID
        var last: UInt64
        var told = false
    }

    private var posted: [Seen<Int64>] = []
    private var attributed: [Seen<String>] = []
    private static let noticedLimit = 16
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var mode = WheelPlan.Tap.off
    private var generation = 0
    private let ownPID = Int64(getpid())
    private let noticed: () -> Void

    var canTap: () -> Bool = { !TestRun.active }

    package init(noticed: @escaping () -> Void = {}) {
        self.noticed = noticed
        posted.reserveCapacity(Self.noticedLimit)
        attributed.reserveCapacity(Self.noticedLimit)
    }

    deinit { stop() }

    package var isRunning: Bool {
        lock.withLock { tap != nil }
    }

    package func hear(device: String, stamp: UInt64) {
        lock.withLock { reports.add(device: device, stamp: stamp) }
    }

    package func set(devices: Set<String>, pids: Set<Int64>) {
        lock.withLock {
            self.devices = devices
            self.pids = pids
        }
    }

    package func takeNoticed() -> (pids: [Int64], devices: [String]) {
        lock.withLock {
            var pids: [Int64] = []
            for index in posted.indices where !posted[index].told {
                posted[index].told = true
                pids.append(posted[index].id)
            }
            var devices: [String] = []
            for index in attributed.indices where !attributed[index].told {
                attributed[index].told = true
                devices.append(attributed[index].id)
            }
            return (pids, devices)
        }
    }

    package func activity() -> (pids: [Int64: UInt64], devices: [String: UInt64]) {
        lock.withLock {
            (Dictionary(posted.map { ($0.id, $0.last) }, uniquingKeysWith: max),
             Dictionary(attributed.map { ($0.id, $0.last) }, uniquingKeysWith: max))
        }
    }

    package func rearm(pids: Set<Int64>? = nil, devices: Set<String>? = nil) {
        lock.withLock {
            posted.removeAll { pids?.contains($0.id) ?? true }
            attributed.removeAll { devices?.contains($0.id) ?? true }
        }
    }

    package func run(_ wanted: WheelPlan.Tap) {
        guard wanted != lock.withLock({ mode }) else { return }
        stop()
        guard wanted != .off, canTap() else { return }
        start(wanted)
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Re-enabled on every event: macOS turns off a tap it judges slow.
            if let port = lock.withLock({ self.tap }) {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .scrollWheel else { return Unmanaged.passUnretained(event) }
        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        if phase != 0 || momentum != 0 {
            return Unmanaged.passUnretained(event)
        }
        let poster = event.getIntegerValueField(.eventSourceUnixProcessID)
        if poster == ownPID {
            return Unmanaged.passUnretained(event)
        }
        let stamp = event.timestamp
        let (turn, fresh) = lock.withLock { () -> (Bool, Bool) in
            let source = MouseScroll.attribution(scrollPhase: phase, momentumPhase: momentum, postingPID: poster,
                                                 ownPID: ownPID, stamp: stamp, reports: reports)
            var fresh = false
            switch source {
            case let .posted(pid):
                fresh = Self.note(pid, at: stamp, in: &posted)
            case let .device(id):
                fresh = Self.note(id, at: stamp, in: &attributed)
            case .touch, .own, .ambiguous, .unknown:
                break
            }
            return (MouseScroll.turns(source, devices: devices, pids: pids), fresh)
        }
        if fresh {
            noticed()
        }
        if turn {
            MouseScroll.reverseVertical(event)
        }
        return Unmanaged.passUnretained(event)
    }

    private static func note<ID: Equatable>(_ id: ID, at stamp: UInt64, in list: inout [Seen<ID>]) -> Bool {
        if let index = list.firstIndex(where: { $0.id == id }) {
            list[index].last = stamp
            return false
        }
        guard list.count < noticedLimit else { return false }
        list.append(Seen(id: id, last: stamp))
        return true
    }

    private func start(_ wanted: WheelPlan.Tap) {
        let mine = lock.withLock { () -> Int? in
            guard thread == nil else { return nil }
            generation += 1
            mode = wanted
            return generation
        }
        guard let mine else { return }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            defer { ready.signal() }
            guard let self else { return }
            let callback: CGEventTapCallBack = { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                return Unmanaged<MouseScrollTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
            }
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .tailAppendEventTap,
                options: wanted == .turn ? .defaultTap : .listenOnly,
                eventsOfInterest: CGEventMask(1 << CGEventType.scrollWheel.rawValue),
                callback: callback,
                userInfo: Unmanaged.passUnretained(self).toOpaque(),
            ) else {
                lock.withLock {
                    if self.generation == mine {
                        self.thread = nil
                        self.mode = .off
                    }
                }
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, source, .commonModes)
            let current = lock.withLock { () -> Bool in
                guard self.generation == mine else { return false }
                self.tap = tap
                self.runLoop = loop
                return true
            }
            guard current else {
                CFMachPortInvalidate(tap)
                return
            }
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "lodestar.mouse-scroll.tap"
        thread.qualityOfService = .userInteractive
        lock.withLock { self.thread = thread }
        thread.start()
        _ = ready.wait(timeout: .now() + 1)
    }

    private func stop() {
        let (tap, loop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer {
                self.tap = nil
                self.runLoop = nil
                self.thread = nil
                self.mode = .off
                self.generation += 1
            }
            return (self.tap, self.runLoop)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let loop {
            CFRunLoopStop(loop)
        }
    }
}
