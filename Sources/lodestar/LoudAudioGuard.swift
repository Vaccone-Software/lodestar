import AppKit
import CoreAudio
import LodestarConfig
import LodestarCore
import Stoic
import Synchronization

/// Volume-up is swallowed: the keys step from the system's own count, which setting the volume does not move.
final class LoudAudioGuard: Sendable {
    private struct Held {
        var device: AudioObjectID
        var elements: [UInt32]
        var ceiling: Float
        var volume: Float
    }

    private struct Listener {
        var object: AudioObjectID
        var address: AudioObjectPropertyAddress
        var block: AudioObjectPropertyListenerBlock
    }

    private struct State {
        var level = LoudAudio.Level.off
        var device: AudioObjectID = 0
        var system: Listener?
        var deviceListeners: [Listener] = []
        var held: Held?
        var putBack = 0
        var noticed = false
        var tap: CFMachPort?
        var loop: CFRunLoop?
        var generation = 0
        var settling = 0
        var later: Task<Void, Never>?
        var callers: [String] = []
        var callListeners: [AudioObjectID: Listener] = [:]
        var processList: Listener?
    }

    private let state = Mutex(State())
    private let notice = Mutex<(@Sendable (LoudAudio.Level) -> Void)?>(nil)
    private let queue = DispatchQueue(label: "lodestar.loud-audio", qos: .userInteractive)

    static let settleDelays: [Duration] = [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2),
                                           .seconds(4), .seconds(8), .seconds(15), .seconds(30)]
    static let confirmDelay = Duration.seconds(2)

    private let live: Bool

    init(live: Bool = !TestRun.active) {
        self.live = live
    }

    func onHeld(_ action: @escaping @Sendable (LoudAudio.Level) -> Void) {
        notice.withLock { $0 = action }
    }

    func configure(level: LoudAudio.Level) {
        guard live else { return }
        queue.async { self.apply(level) }
    }

    func apply(_ level: LoudAudio.Level) {
        let was = state.withLock { s in
            defer { s.level = level }
            if s.level != level {
                s.noticed = false
            }
            return s.level
        }
        guard was != level else { return }
        Log.info("loud-audio", ["level": level.rawValue])
        if was != .off, level != .off {
            refresh()
        } else if level != .off {
            let address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
            if let listener = listen(Self.system, address, { [weak self] in self?.refresh() }) {
                state.withLock { $0.system = listener }
            }
            watchCalls()
            refresh()
        } else {
            if let listener = state.withLock({ s in defer { s.system = nil; s.later?.cancel(); s.later = nil }; return s.system }) {
                remove(listener)
            }
            release(reason: "off")
            watch(0)
            unwatchCalls()
        }
    }

    private func watchCalls() {
        guard state.withLock({ $0.level != .off }) else { return }
        if state.withLock({ $0.processList == nil }) {
            let address = Self.address(kAudioHardwarePropertyProcessObjectList)
            if let listener = listen(Self.system, address, { [weak self] in self?.watchCalls() }) {
                state.withLock { $0.processList = listener }
            }
        }
        let processes = Self.processes().filter {
            Self.bundle($0).map(LoudAudio.isCall) == true
        }
        let processSet = Set(processes)
        let (new, gone) = state.withLock { s -> ([AudioObjectID], [Listener]) in
            let new = processes.filter { s.callListeners[$0] == nil }
            let gone = s.callListeners.filter { !processSet.contains($0.key) }
            gone.keys.forEach { s.callListeners[$0] = nil }
            return (new, Array(gone.values))
        }
        gone.forEach(remove)
        for process in new {
            let input = Self.address(kAudioProcessPropertyIsRunningInput)
            if let listener = listen(process, input, { [weak self] in self?.callsChanged() }) {
                state.withLock { $0.callListeners[process] = listener }
            }
        }
        callsChanged()
    }

    private func unwatchCalls() {
        let listeners = state.withLock { s -> [Listener] in
            defer {
                s.callListeners = [:]
                s.processList = nil
                s.callers = []
            }
            return Array(s.callListeners.values) + [s.processList].compactMap(\.self)
        }
        listeners.forEach(remove)
    }

    private func callsChanged() {
        guard state.withLock({ $0.level != .off }) else { return }
        let callers = Self.processes().filter { process in
            Self.read(process, Self.address(kAudioProcessPropertyIsRunningInput), UInt32(0)) == 1
        }.compactMap(Self.bundle).filter(LoudAudio.isCall).sorted()
        let was = state.withLock { s -> [String] in
            defer { s.callers = callers }
            return s.callers
        }
        guard was.isEmpty != callers.isEmpty else { return }
        Log.info("loud-audio", ["call": callers.isEmpty ? "ended" : "began", "apps": (callers.isEmpty ? was : callers).joined(separator: ",")])
        refresh()
    }

    private func refresh() {
        let level = state.withLock { $0.level }
        guard level != .off else { return }
        let device = Self.read(Self.system, Self.address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)) ?? 0
        watch(device)
        guard device != 0, Self.isHeadphones(device) else {
            release(reason: "not headphones")
            return
        }
        let transport = Self.read(device, Self.address(kAudioDevicePropertyTransportType), UInt32(0))
        let fullScale = LoudAudio.fullScaleDBA(transport: transport)
        let call = state.withLock { !$0.callers.isEmpty }
        guard let ceilingDecibels = level.ceilingDecibels(fullScaleDBA: fullScale, call: call) else { return }
        let elements = Self.volumeElements(device)
        let bluetooth = LoudAudio.isBluetooth(transport: transport)
        let decibels: (Float) -> Float? = { scalar in
            guard let first = elements.first else { return nil }
            return bluetooth ? LoudAudio.bluetoothDecibels(scalar) : Self.decibels(device, first, scalar: scalar)
        }
        guard let first = elements.first,
              let ceiling = LoudAudio.ceilingScalar(ceilingDecibels, decibels: decibels)
        else {
            release(reason: "no volume curve")
            settleLater(curve: elements.first.map { Self.curveText(device, $0) } ?? "none")
            return
        }
        state.withLock { $0.settling = 0 }
        let volume = elements.compactMap { Self.scalar(device, $0) }.max() ?? 0
        // A Bluetooth headset swaps its volume controls and curve when a call opens its microphone.
        let (unchanged, stale) = state.withLock { s -> (Bool, [Listener]) in
            let unchanged = s.held?.device == device && s.held?.elements == elements && s.held?.ceiling == ceiling
            if s.held?.device != device {
                s.putBack = 0
                s.noticed = false
            }
            s.held = Held(device: device, elements: elements, ceiling: ceiling, volume: volume)
            guard !unchanged else { return (true, []) }
            let stale = s.deviceListeners.filter { Self.isHoldListener($0) }
            s.deviceListeners.removeAll { Self.isHoldListener($0) }
            return (false, stale)
        }
        if !unchanged {
            stale.forEach(remove)
            for element in elements {
                let volume = Self.address(kAudioDevicePropertyVolumeScalar, Self.output, element)
                if let listener = listen(device, volume, { [weak self] in self?.volumeMoved() }) {
                    state.withLock { $0.deviceListeners.append(listener) }
                }
                let range = Self.address(kAudioDevicePropertyVolumeRangeDecibels, Self.output, element)
                if let listener = listen(device, range, { [weak self] in self?.refresh() }) {
                    state.withLock { $0.deviceListeners.append(listener) }
                }
            }
            Log.info("loud-audio", ["held": "headphones", "elements": elements.map(String.init).joined(separator: ","),
                                    "full-scale-dba": Int(fullScale), "call": call,
                                    "curve-db": bluetooth ? "bluetooth" : Self.curveText(device, first),
                                    "reported-curve-db": Self.curveText(device, first),
                                    "ceiling-db": String(format: "%.1f", ceilingDecibels),
                                    "ceiling": String(format: "%.3f", ceiling),
                                    "volume-db": String(format: "%.1f", decibels(volume) ?? 0)])
            refreshLater(after: Self.confirmDelay)
        }
        putBackIfOver()
        startTap()
    }

    private func settleLater(curve: String) {
        let attempt = state.withLock { s -> Int? in
            guard s.settling < Self.settleDelays.count else { return nil }
            defer { s.settling += 1 }
            return s.settling
        }
        guard let attempt else {
            Log.info("loud-audio", ["unsettled": "gave up", "curve-db": curve])
            return
        }
        if attempt == 0 {
            Log.info("loud-audio", ["unsettled": "volume curve", "curve-db": curve])
        }
        refreshLater(after: Self.settleDelays[attempt])
    }

    private func refreshLater(after delay: Duration) {
        let task = Task { [weak self] in
            do { try await Ambient.sleep(for: delay) } catch { return }
            self?.queue.async { self?.refresh() }
        }
        state.withLock { s in
            s.later?.cancel()
            s.later = task
        }
    }

    private func watch(_ device: AudioObjectID) {
        let (old, listeners) = state.withLock { s -> (AudioObjectID, [Listener]) in
            guard s.device != device else { return (device, []) }
            defer { s.device = device; s.deviceListeners = [] }
            return (s.device, s.deviceListeners)
        }
        guard old != device else { return }
        state.withLock { $0.settling = 0 }
        listeners.forEach(remove)
        state.withLock {
            if $0.held?.device == old {
                $0.held = nil
            }
        }
        guard device != 0 else { return }
        let layout = [
            Self.address(kAudioDevicePropertyDataSource, Self.output),
            Self.address(kAudioDevicePropertyStreams, Self.output),
            Self.address(kAudioDevicePropertyNominalSampleRate),
            Self.address(kAudioObjectPropertyControlList),
        ]
        for address in layout {
            if let listener = listen(device, address, { [weak self] in self?.refresh() }) {
                state.withLock { $0.deviceListeners.append(listener) }
            }
        }
    }

    private func volumeMoved() {
        guard let held = state.withLock({ $0.held }) else { return }
        let volume = held.elements.compactMap { Self.scalar(held.device, $0) }.max() ?? 0
        state.withLock { $0.held?.volume = volume }
        putBackIfOver()
    }

    private func putBackIfOver() {
        guard let held = state.withLock({ $0.held }) else { return }
        var moved = false
        for element in held.elements {
            guard let volume = Self.scalar(held.device, element), LoudAudio.isOver(volume, ceiling: held.ceiling) else {
                continue
            }
            var value = held.ceiling
            var address = Self.address(kAudioDevicePropertyVolumeScalar, Self.output, element)
            let status = AudioObjectSetPropertyData(held.device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
            if status == noErr {
                moved = true
            } else {
                Log.error("loud-audio", ["put-back": "failed", "status": status])
            }
        }
        if moved {
            state.withLock { s in
                s.putBack += 1
                s.held?.volume = held.ceiling
            }
            noticeOnce()
        }
    }

    private func release(reason: String) {
        let (held, putBack, listeners) = state.withLock { s -> (Held?, Int, [Listener]) in
            defer {
                s.held = nil
                s.putBack = 0
                s.noticed = false
            }
            let volumeListeners = s.deviceListeners.filter { Self.isHoldListener($0) }
            s.deviceListeners.removeAll { Self.isHoldListener($0) }
            return (s.held, s.putBack, volumeListeners)
        }
        listeners.forEach(remove)
        stopTap()
        if held != nil {
            Log.info("loud-audio", ["released": reason, "put-back": putBack])
        }
    }

    private static func isHoldListener(_ listener: Listener) -> Bool {
        [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyVolumeRangeDecibels].contains(listener.address.mSelector)
    }

    private func raiseToCeiling() {
        guard let held = state.withLock({ $0.held }) else { return }
        var raised = false
        for element in held.elements {
            guard let volume = Self.scalar(held.device, element), volume < held.ceiling - LoudAudio.tolerance else { continue }
            var value = held.ceiling
            var address = Self.address(kAudioDevicePropertyVolumeScalar, Self.output, element)
            let status = AudioObjectSetPropertyData(held.device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
            if status == noErr {
                raised = true
            } else {
                Log.error("loud-audio", ["raise": "failed", "status": status])
            }
        }
        if raised {
            state.withLock { $0.held?.volume = held.ceiling }
        }
        for element in Set([kAudioObjectPropertyElementMain] + held.elements) {
            var address = Self.address(kAudioDevicePropertyMute, Self.output, element)
            guard Self.read(held.device, address, UInt32(0)) == 1 else { continue }
            var off: UInt32 = 0
            AudioObjectSetPropertyData(held.device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &off)
        }
        putBackIfOver()
    }

    private func listen(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress,
                        _ action: @escaping @Sendable () -> Void) -> Listener?
    {
        var address = address
        let block: AudioObjectPropertyListenerBlock = { _, _ in action() }
        guard AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr else { return nil }
        return Listener(object: object, address: address, block: block)
    }

    private func remove(_ listener: Listener) {
        var address = listener.address
        AudioObjectRemovePropertyListenerBlock(listener.object, &address, queue, listener.block)
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        autoreleasepool {
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let port = state.withLock({ $0.tap }) {
                    CGEvent.tapEnable(tap: port, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }
            guard type.rawValue == Self.systemDefined, let key = NSEvent(cgEvent: event),
                  LoudAudio.isVolumeUp(subtype: Int(key.subtype.rawValue), data1: key.data1)
            else {
                return Unmanaged.passUnretained(event)
            }
            let fine = event.flags.contains(.maskAlternate) && event.flags.contains(.maskShift)
            let swallow = state.withLock { s in
                s.held.map { LoudAudio.swallowsVolumeUp(at: $0.volume, step: LoudAudio.keyStep(fine: fine), ceiling: $0.ceiling) }
                    ?? false
            }
            guard swallow else { return Unmanaged.passUnretained(event) }
            if live, LoudAudio.isPress(data1: key.data1) {
                queue.async { [weak self] in self?.raiseToCeiling() }
            }
            noticeOnce()
            return nil
        }
    }

    private func noticeOnce() {
        let level = state.withLock { s -> LoudAudio.Level? in
            guard s.held != nil, !s.noticed else { return nil }
            s.noticed = true
            return s.level
        }
        guard let level, let action = notice.withLock({ $0 }) else { return }
        action(level)
    }

    func pretendHeld(ceiling: Float?, volume: Float, level: LoudAudio.Level = .standard) {
        state.withLock { s in
            s.held = ceiling.map { Held(device: 0, elements: [], ceiling: $0, volume: volume) }
            s.level = level
        }
    }

    var isTapping: Bool {
        state.withLock { $0.tap != nil }
    }

    private func startTap() {
        let mine = state.withLock { s -> Int? in
            guard s.tap == nil else { return nil }
            s.generation += 1
            return s.generation
        }
        guard let mine else { return }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            defer { ready.signal() }
            guard let self else { return }
            let callback: CGEventTapCallBack = { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                return Unmanaged<LoudAudioGuard>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
            }
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: CGEventMask(1) << CGEventMask(Self.systemDefined),
                callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque(),
            ) else {
                Log.error("loud-audio", ["tap": "not made"])
                return
            }
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
            let current = state.withLock { s -> Bool in
                guard s.generation == mine else { return false }
                s.tap = tap
                s.loop = loop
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
        thread.name = "lodestar.loud-audio.tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        _ = ready.wait(timeout: .now() + 1)
    }

    private func stopTap() {
        let (tap, loop) = state.withLock { s -> (CFMachPort?, CFRunLoop?) in
            defer {
                s.tap = nil
                s.loop = nil
                s.generation += 1
            }
            return (s.tap, s.loop)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let loop {
            CFRunLoopStop(loop)
        }
    }

    // NX_SYSDEFINED: the event type media keys arrive as.
    private static let systemDefined: UInt32 = 14

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let output = kAudioDevicePropertyScopeOutput

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                _ element: UInt32 = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress
    {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func read<T: BitwiseCopyable>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress,
                                                 _ initial: T) -> T?
    {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func isHeadphones(_ device: AudioObjectID) -> Bool {
        let stream = read(device, address(kAudioDevicePropertyStreams, output), AudioObjectID(0))
        let terminal = stream.flatMap { read($0, address(kAudioStreamPropertyTerminalType), UInt32(0)) }
        let source = read(device, address(kAudioDevicePropertyDataSource, output), UInt32(0))
        return LoudAudio.isHeadphones(terminal: terminal, dataSource: source)
    }

    private static func volumeElements(_ device: AudioObjectID) -> [UInt32] {
        let main = address(kAudioDevicePropertyVolumeScalar, output, kAudioObjectPropertyElementMain)
        var probe = main
        if AudioObjectHasProperty(device, &probe) {
            return [kAudioObjectPropertyElementMain]
        }
        return [1, 2].filter { element in
            var channel = address(kAudioDevicePropertyVolumeScalar, output, element)
            return AudioObjectHasProperty(device, &channel)
        }
    }

    private static func processes() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func bundle(_ process: AudioObjectID) -> String? {
        var address = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func scalar(_ device: AudioObjectID, _ element: UInt32) -> Float32? {
        read(device, address(kAudioDevicePropertyVolumeScalar, output, element), Float32(0))
    }

    private static func curveText(_ device: AudioObjectID, _ element: UInt32) -> String {
        let ends = [Float32(0), 1].map { decibels(device, element, scalar: $0).map { String(format: "%.1f", $0) } ?? "?" }
        return ends.joined(separator: "…")
    }

    /// Not kAudioDevicePropertyVolumeDecibels, which misreads Bluetooth headsets (−75 on a −40…0 range).
    private static func decibels(_ device: AudioObjectID, _ element: UInt32, scalar: Float32) -> Float32? {
        read(device, address(kAudioDevicePropertyVolumeScalarToDecibels, output, element), scalar)
    }
}
