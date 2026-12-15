import AVFoundation
import Foundation
import LodestarCore
import LodestarLanguage
import LodestarShell
import Speech
import Stoic
import StoicTime
import Synchronization

enum SpeechStart {
    // A cold Bluetooth hands-free link can take about 2.5 s to start; the budget must stay under the draft's watchdog.
    static let deadline: TimeInterval = 2.5
    static let attempts = 2
    static let settleSeconds: TimeInterval = 0.65
    static var startBudget: TimeInterval {
        Double(attempts) * deadline + Double(attempts - 1) * settleSeconds
    }

    // prepareToAnalyze and start(inputSequence:) never return while the speech stack is wedged, as after an OS update.
    static let prepareDeadline: TimeInterval = 3
    static let minimumStart: TimeInterval = 0.25

    static func canBegin(remaining: TimeInterval, owing settle: TimeInterval) -> Bool {
        remaining > settle + minimumStart
    }

    static let bridgeDeadline: TimeInterval = 1

    enum Label {
        static let prepare = "speech.prepare"
        static let bridge = "speech.bridge"
        static let start = "speech.start"
    }

    struct TimedOut: Error, CustomStringConvertible {
        var description: String {
            "the microphone did not answer"
        }
    }

    struct Wedged: Error, CustomStringConvertible {
        let label: String
        var description: String {
            "\(label) is wedged"
        }
    }

    static func unstarted(wedged: Bool) -> SpeechState {
        wedged ? .wedged : .failed("the microphone could not start")
    }

    static func prepare<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withDeadline(prepareDeadline, label: Label.prepare, work)
    }

    static func openBridge<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withDeadline(bridgeDeadline, label: Label.bridge, work)
    }

    static func startAudio<T: Sendable>(within seconds: TimeInterval,
                                        _ work: @escaping @Sendable () async throws -> T) async throws -> T
    {
        try await withDeadline(seconds, label: Label.start, work)
    }

    /// Not a task group: it waits for every child, so a start stuck in a continuation would hold the deadline.
    static func withDeadline<T: Sendable>(
        _ seconds: TimeInterval,
        label: String,
        limit: Int = 4,
        _ work: @escaping @Sendable () async throws -> T,
    ) async throws -> T {
        do throws(PolicyError<any Error>) {
            return try await abandoningAsyncAfter(.seconds(seconds), label: label, limit: limit) {
                try await work()
            }
        } catch {
            switch error {
            case let .failed(failure):
                throw failure
            case let .rejected(rejection):
                if rejection.isCancellation {
                    throw CancellationError()
                }
                if rejection.reason == .abandonmentLimit {
                    throw Wedged(label: label)
                }
                throw TimedOut()
            }
        }
    }

    typealias Started = (format: AVAudioFormat, name: String?)
    enum Outcome {
        case started(Started)
        case unstarted(wedged: Bool)
        case ended
    }

    static func startLoop(
        began: ContinuousClock.Instant,
        isolation _: isolated (any Actor)? = #isolation,
        start: (_ within: TimeInterval) async throws -> Started,
        bridgeAgain: () -> Void,
        stopped: () -> Bool,
        stopOwnBridge: () -> Void,
        say: (SpeechState) -> Void,
    ) async -> Outcome {
        var started: Started?
        var attempt = 0
        var wedged = false
        while started == nil, attempt < SpeechStart.attempts {
            attempt += 1
            if attempt > 1 {
                bridgeAgain()
                // stoic:allow(discarded-try): Ambient.sleep throws only CancellationError, which is no failure to record; a cancelled settle ends the wait early, and the guard on the next line asks stopped() before anything is started.
                try? await Ambient.sleep(for: .seconds(SpeechStart.settleSeconds))
                guard !stopped() else { stopOwnBridge(); return .ended }
            }
            let remaining = SpeechStart.startBudget - began.secondsElapsed
            guard SpeechStart.canBegin(remaining: remaining, owing: 0) else { break }
            do {
                started = try await start(remaining)
            } catch is CancellationError {
                stopOwnBridge()
                return .ended
            } catch is AudioInput.Superseded {
                stopOwnBridge()
                return .ended
            } catch let off as AudioInput.InputOff {
                stopOwnBridge()
                say(.failed(off.why))
                return .ended
            } catch let stuck as SpeechStart.Wedged {
                Log.error("draft", ["speech": "audio start is wedged", "label": stuck.label,
                                    "attempt": attempt])
                wedged = true
                break
            } catch is SpeechStart.TimedOut {
                Log.info("draft", ["speech": "audio start timed out", "attempt": attempt,
                                   "seconds": (began.secondsElapsed * 10).rounded() / 10])
                break
            } catch {
                Log.info("draft", ["speech": "audio start failed", "attempt": attempt,
                                   "error": "\(error)"])
            }
        }
        if let started {
            return .started(started)
        }
        return .unstarted(wedged: wedged)
    }
}

package enum SpeechState: Equatable {
    case preparing(progress: Double?)
    case listening(input: String?)
    case paused
    case denied
    case unavailable
    case failed(String)
    case wedged

    static let modelNotInstalled = "the speech model could not be installed"

    var retries: Bool {
        guard case let .failed(why) = self else { return false }
        return why != Self.modelNotInstalled
    }

    var asksAgain: Bool {
        retries || self == .wedged
    }
}

package protocol SpeechSession: AnyObject {
    var isAvailable: Bool { get }
    func warm(input: String?)
    func listen(input: String?,
                onState: @escaping (SpeechState) -> Void,
                onLevel: @escaping (Float, Double) -> Void,
                onAlive: @escaping () -> Void,
                onVolatile: @escaping (String) -> Void,
                onSettled: @escaping (Heard) -> Void)
    var held: HeldAudio { get }
    func pause()
    func resume()
    func stop(completion: @escaping () -> Void)
    func feed(file: URL) -> Bool
}

package final class AnalyzerSpeechSession: SpeechSession {
    fileprivate var box: Any?
    // One engine per process: two sessions on one input bus crash inside installTapOnBus.
    private let microphone = AudioInput()
    private let bridge = BridgeMic()
    package let held = HeldAudio()
    package var live: () -> LiveEar? = { nil }

    package init() {}

    package var isAvailable: Bool {
        if #available(macOS 26, *) {
            return SpeechTranscriber.isAvailable
        }
        return false
    }

    package func warm(input: String?) {
        guard #available(macOS 26, *) else { return }
        microphone.prepare(device: input)
        Task { await AnalyzerBox.warm() }
    }

    package func listen(input: String?,
                        onState: @escaping (SpeechState) -> Void,
                        onLevel: @escaping (Float, Double) -> Void,
                        onAlive: @escaping () -> Void,
                        onVolatile: @escaping (String) -> Void,
                        onSettled: @escaping (Heard) -> Void)
    {
        guard #available(macOS 26, *) else { onState(.unavailable); return }
        microphone.stop()
        bridge.stop()
        if let old = box as? AnalyzerBox {
            Task { await old.stop() }
        }
        held.clear()
        let box = AnalyzerBox(microphone: microphone, bridge: bridge, held: held, live: live())
        self.box = box
        Task { await box.listen(input: input,
                                stillWanted: { [weak self] in (self?.box as AnyObject?) === box },
                                onState: onState, onLevel: onLevel, onAlive: onAlive,
                                onVolatile: onVolatile, onSettled: onSettled) }
    }

    package func pause() {
        microphone.pause()
        bridge.pause()
    }

    package func resume() {
        microphone.resume()
        bridge.resume()
    }

    package func stop(completion: @escaping () -> Void) {
        guard #available(macOS 26, *), let box = box as? AnalyzerBox else { completion(); return }
        self.box = nil
        microphone.stop()
        bridge.stop()
        Task {
            await box.stop()
            await MainActor.run { completion() }
        }
    }
}

package extension AnalyzerSpeechSession {
    func feed(file: URL) -> Bool {
        guard #available(macOS 26, *), let box = box as? AnalyzerBox else { return false }
        Task { await box.feed(file: file) }
        return true
    }
}

// Engine work stays off main: main hosts the event tap, and macOS disables a tap whose thread stops answering.
// stoic:allow(unchecked-sendable): `engine`, `engineDevice`, `engineFormat`, `tapInstalled`, `observer`, `inFlight`, `rebuildPending`, `refusal`, `runningTicket`, `sessionNumber`, `engineGeneration` and `keeper` are touched only on `queue`, a serial queue (each method that uses them asserts `dispatchPrecondition(condition: .onQueue(queue))` or runs inside `queue.async` or `queue.sync`); `tick`, `nextTicket` and `newestTicket` only under `tickLock`; `delivered` and `signalled` only under `deliveryLock`; `stand` exists in debug builds only, and a test sets it before a session starts
package final class AudioInput: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.vaccone.lodestar.audio", qos: .userInitiated)
    private var engine: AVAudioEngine?
    // An input node fixes its formats at first sight; a new device or sample rate needs a new engine (-10868 or silence).
    private var engineDevice: AudioDeviceID?
    private var engineFormat: (rate: Double, channels: UInt32)?
    private var tapInstalled = false
    private var observer: NSObjectProtocol?
    private var inFlight: (device: String?, sink: (AVAudioPCMBuffer) -> Void, lost: () -> Void)?
    private var rebuildPending = false
    private var refusal: (device: AudioDeviceID, rate: Double?, at: Date)?
    static let refusalMemory: TimeInterval = 30
    private let tickLock = NSLock()
    private var tick = 0
    private var nextTicket = 0
    private var newestTicket = 0
    private var runningTicket: Int?
    func reserveTicket() -> Int {
        tickLock.lock(); defer { tickLock.unlock() }
        nextTicket += 1
        return nextTicket
    }

    private func supersededByNewer(_ ticket: Int) -> Bool {
        tickLock.lock(); defer { tickLock.unlock() }
        return ticket < newestTicket
    }

    private func asked(start ticket: Int) -> Bool {
        tickLock.lock(); defer { tickLock.unlock() }
        guard ticket >= newestTicket else { return false }
        newestTicket = ticket
        tick += 1
        return true
    }

    struct Superseded: Error, CustomStringConvertible {
        var description: String {
            "a newer session began"
        }
    }

    private func bumpTick() {
        tickLock.lock(); tick += 1; tickLock.unlock()
    }

    private func currentTick() -> Int {
        tickLock.lock(); defer { tickLock.unlock() }; return tick
    }

    private var sessionNumber = 0
    static let rebuildCap = 6
    private var engineGeneration = 0
    private let deliveryLock = NSLock()
    private var delivered = 0
    private var signalled = false
    private var keeper = AudioKeeper()
    static let windowsToWriteOff = 2
    static let deafnessSeconds: TimeInterval = 1.5
    static let radioDeafnessSeconds: TimeInterval = 4

    static func indicts(ranFor: TimeInterval?, signalled: Bool, window: TimeInterval) -> Bool {
        guard let ranFor, !signalled else { return false }
        return ranFor >= window
    }

    static func deafnessWindow(bluetooth: Bool) -> TimeInterval {
        bluetooth ? radioDeafnessSeconds : deafnessSeconds
    }

    enum Choice: Equatable {
        case device(AudioDeviceID?)
        case off(String)
    }

    static let lidClosedWhy = "the lid is closed, so the Mac's microphone is off"

    struct InputOff: Error, CustomStringConvertible {
        let why: String
        var description: String {
            why
        }
    }

    static func choose(wanted: AudioDeviceID?, systemDefault: AudioDeviceID?,
                       writtenOff: Set<AudioDeviceID>, builtIn: AudioDeviceID?,
                       lidClosed: Bool = false, headset: AudioDeviceID? = nil) -> Choice
    {
        let builtInOff = lidClosed && builtIn != nil
        if let wanted {
            if builtInOff, wanted == builtIn {
                return .off(lidClosedWhy)
            }
            return .device(wanted)
        }
        let candidates: [AudioDeviceID?] = if let systemDefault, !writtenOff.contains(systemDefault) {
            [systemDefault, headset]
        } else {
            [builtIn, headset, systemDefault]
        }
        for case let candidate? in candidates where !writtenOff.contains(candidate) {
            if builtInOff, candidate == builtIn {
                continue
            }
            return .device(candidate)
        }
        if builtInOff {
            return .off(lidClosedWhy)
        }
        return .device(systemDefault ?? builtIn)
    }

    static func writeOffHolds(roster: Set<AudioDeviceID>, chargedUnder: Set<AudioDeviceID>) -> Bool {
        roster == chargedUnder
    }

    static func hasSignal(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return false }
        let samples = UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
        var sum: Float = 0
        for sample in samples {
            sum += sample * sample
        }
        return (sum / Float(samples.count)).squareRoot() > 1e-5
    }

    init() {}

    #if DEBUG
        struct Stand {
            var start: (_ device: String?) throws -> (format: AVAudioFormat, name: String?)
            var stopped: () -> Void
        }

        var stand: Stand?
        func drain() {
            queue.sync {}
        }

        var tickForTests: Int {
            currentTick()
        }

        var keeperForTests: AudioKeeper {
            queue.sync { keeper }
        }

        var sessionInFlight: Bool {
            queue.sync { inFlight != nil }
        }
    #endif

    static func engineIsStale(hasEngine: Bool, builtFor: AudioDeviceID?, target: AudioDeviceID?,
                              attempt: Int, deaf: Bool,
                              nowReading: (rate: Double, channels: UInt32)?,
                              builtReading: (rate: Double, channels: UInt32)?) -> Bool
    {
        if !hasEngine || deaf || attempt > 0 {
            return true
        }
        if builtFor != target {
            return true
        }
        guard let nowReading, let builtReading else { return true }
        return nowReading != builtReading
    }

    private func deliveredCount() -> Int {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        return delivered
    }

    private func heardSignal() -> Bool {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        return signalled
    }

    private var deafnessWindow: TimeInterval {
        Self.deafnessWindow(bluetooth: engineDevice.map(Self.isBluetooth) ?? false)
    }

    /// The change notice arrives on the engine IO queue, which waits: only hop, never call the engine or keep the object.
    private func observe(_ fresh: AVAudioEngine) {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        engineGeneration += 1
        let generation = engineGeneration
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: fresh, queue: nil,
        ) { [weak self] _ in
            self?.queue.async { self?.configurationChanged(generation: generation) }
        }
    }

    /// Restart in place: rebuilding on every change makes each new engine post another change.
    private func configurationChanged(generation: Int) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let engine, generation == engineGeneration else { return }
        guard inFlight != nil else {
            Log.info("draft", ["speech": "audio configuration changed", "idle": true])
            discard()
            return
        }
        if engine.isRunning {
            Log.info("draft", ["speech": "audio configuration changed", "running": true])
            return
        }
        guard keeper.changed() else {
            Log.info("draft", ["speech": "audio configuration changed", "paused": true])
            return
        }
        guard !rebuildPending else { return }
        rebuildPending = true
        restart(attempt: 1, session: sessionNumber)
    }

    private func restart(attempt: Int, session: Int) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard inFlight != nil, session == sessionNumber, let engine else { rebuildPending = false; return }
        if engine.isRunning {
            rebuildPending = false; return
        }
        if let moved = Self.rateMoved(built: engineFormat, now: Self.reading(of: engine)) {
            Log.info("draft", ["speech": "audio configuration changed", "stale": true,
                               "fromHz": Int(moved.from), "toHz": Int(moved.to)])
            if let device = engineDevice, Self.isBluetooth(device) {
                refusal = (device, moved.from, Moment.now.date)
            }
            rebuildPending = false
            rebuild(attempt: 1, session: session)
            return
        }
        engine.prepare()
        do {
            try engine.start()
            rebuildPending = false
            keeper.ran(running: engine.isRunning, at: Moment.now.date)
            Log.info("draft", ["speech": "audio configuration changed", "restarted": true, "attempt": attempt])
        } catch {
            Log.info("draft", ["speech": "audio configuration changed",
                               "restart failed": "\(error)", "attempt": attempt])
            guard attempt < 4 else {
                rebuildPending = false
                rebuild(attempt: 1, session: session)
                return
            }
            after(.milliseconds(650), on: queue) { [weak self] in
                self?.restart(attempt: attempt + 1, session: session)
            }
        }
    }

    private func rebuild(attempt: Int, session: Int? = nil) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let inFlight else { return }
        let session = session ?? sessionNumber
        guard session == sessionNumber else { return }
        guard keeper.mayRebuild() else {
            Log.info("draft", ["speech": "audio configuration changed", "rebuilds": keeper.rebuilds, "gaveUp": true])
            lose(inFlight.lost)
            return
        }
        do {
            let started = try startNow(device: inFlight.device, sink: inFlight.sink, lost: inFlight.lost, fresh: true)
            Log.info("draft", ["speech": "audio configuration changed", "rebuilt": true,
                               "attempt": attempt, "inHz": Int(started.format.sampleRate)])
        } catch {
            Log.info("draft", ["speech": "audio configuration changed",
                               "rebuild failed": "\(error)", "attempt": attempt])
            guard attempt < 4 else { lose(inFlight.lost); return }
            after(.milliseconds(650), on: queue) { [weak self] in
                self?.rebuild(attempt: attempt + 1, session: session)
            }
        }
    }

    private func lose(_ lost: () -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        Log.info("draft", ["speech": "microphone lost"])
        stopNow()
        lost()
    }

    private func discard() {
        dispatchPrecondition(condition: .onQueue(queue))
        // Unregister before teardown: tearing an engine down posts the same notice.
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        if let engine {
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
            }
            engine.stop()
            retire(engine)
        }
        engine = nil
        engineDevice = nil
        engineFormat = nil
        tapInstalled = false
    }

    /// Keep a discarded engine five minutes: AVFAudio sends in-flight property changes to a freed engine and crashes.
    private func retire(_ engine: AVAudioEngine) {
        after(.seconds(Self.retirement), on: queue) { withExtendedLifetime(engine) {} }
    }

    static let retirement: TimeInterval = 300

    private func build(for target: AudioDeviceID?) -> AVAudioEngine {
        dispatchPrecondition(condition: .onQueue(queue))
        let fresh = AVAudioEngine()
        // Set the device before the node reports a format, so the formats it fixes are this device's.
        if let target, let unit = fresh.inputNode.audioUnit {
            _ = Self.use(target, on: unit)
        }
        let format = fresh.inputNode.inputFormat(forBus: 0)
        observe(fresh)
        engine = fresh
        engineDevice = target
        engineFormat = (format.sampleRate, format.channelCount)
        return fresh
    }

    static func transportClass(named name: String) -> String? {
        guard let id = inputDevices().first(where: { $0.name == name })?.id,
              let transport = transport(of: id) else { return nil }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "built-in"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "bluetooth"
        case kAudioDeviceTransportTypeUSB: return "usb"
        default: return "other"
        }
    }

    package static func inputDevices() -> [(id: AudioDeviceID, name: String)] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain,
            )
            var streamBytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamBytes) == noErr,
                  streamBytes > 0, let name = name(of: id) else { return nil }
            return (id, name)
        }
    }

    static func name(of id: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let name = value?.takeRetainedValue() else { return nil }
        return name as String
    }

    static func builtInInput() -> AudioDeviceID? {
        inputDevices().first { transport(of: $0.id) == kAudioDeviceTransportTypeBuiltIn }?.id
    }

    static func transport(of id: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport) == noErr
        else { return nil }
        return transport
    }

    static func isBluetooth(_ id: AudioDeviceID) -> Bool {
        let transport = transport(of: id)
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    static func nominalRate(of id: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr, rate > 0
        else { return nil }
        return rate
    }

    private static func reading(of engine: AVAudioEngine) -> (rate: Double, channels: UInt32) {
        let format = engine.inputNode.inputFormat(forBus: 0)
        return (format.sampleRate, format.channelCount)
    }

    static func rateMoved(built: (rate: Double, channels: UInt32)?,
                          now: (rate: Double, channels: UInt32)?) -> (from: Double, to: Double)?
    {
        guard let built, let now, built.rate > 0, now.rate > 0, built.rate != now.rate else { return nil }
        return (built.rate, now.rate)
    }

    static func owesSettle(refusal: (device: AudioDeviceID, at: Date)?, device: AudioDeviceID?,
                           now: Date) -> Bool
    {
        guard let refusal, let device, refusal.device == device else { return false }
        return now.timeIntervalSince(refusal.at) < refusalMemory
    }

    static func settleOwed(refusal: (device: AudioDeviceID, rate: Double?, at: Date)?,
                           device: AudioDeviceID?, rate: Double?, now: Date) -> TimeInterval
    {
        guard let refusal,
              owesSettle(refusal: (refusal.device, refusal.at), device: device, now: now),
              RateSettle.flipComing(from: refusal.rate, rate: rate) else { return 0 }
        return RateSettle.deadline
    }

    static func mayBegin(owing settle: TimeInterval, until: Date?, now: Date) -> Bool {
        guard let until else { return true }
        return SpeechStart.canBegin(remaining: until.timeIntervalSince(now), owing: settle)
    }

    struct NotBegun: LocalizedError, CustomStringConvertible {
        let owed: TimeInterval
        let remaining: TimeInterval
        var errorDescription: String? {
            description
        }

        var description: String {
            "the wait the radio is owed, up to \(String(format: "%.1f", owed)) s, does not fit in the \(String(format: "%.1f", max(0, remaining))) s left"
        }
    }

    struct StaleRate: LocalizedError {
        let from: Double
        let to: Double
        var errorDescription: String? {
            "the input moved from \(Int(from)) Hz to \(Int(to)) Hz"
        }
    }

    private func settle(_ device: AudioDeviceID, from stale: Double?, tick: Int) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        let began = ContinuousClock.now
        let outcome = RateSettle.wait(
            from: stale, rate: { Self.nominalRate(of: device) },
            superseded: { self.currentTick() != tick },
            clock: { began.secondsElapsed },
            pause: { Thread.sleep(forTimeInterval: $0) },
        )
        switch outcome {
        case let .settled(rate, seconds):
            Log.info("draft", ["speech": "input rate settled", "fromHz": Int(stale ?? 0),
                               "toHz": Int(rate), "ms": Int(seconds * 1000)])
        case let .timedOut(rate, seconds):
            Log.info("draft", ["speech": "input rate did not settle", "hz": Int(rate ?? 0),
                               "ms": Int(seconds * 1000)])
        case let .alreadyThere(rate):
            Log.info("draft", ["speech": "input already at a phone rate, not waiting", "hz": Int(rate)])
        case .unreadable:
            break
        case .superseded:
            throw NSError(domain: "draft", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "the start was replaced"])
        }
    }

    static func defaultInput() -> AudioDeviceID? {
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                &address, 0, nil, &size, &device)
        guard status == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }

    package static var defaultInputName: String? {
        defaultInput().flatMap(name(of:))
    }

    private static func device(of unit: AudioUnit) -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global, 0, &id, &size)
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    static func use(_ id: AudioDeviceID, on unit: AudioUnit) -> Bool {
        var device = id
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                    kAudioUnitScope_Global, 0, &device,
                                    UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr
    }

    func start(device: String?, ticket: Int, sink: @escaping (AVAudioPCMBuffer) -> Void,
               lost: @escaping () -> Void = {},
               until: Date? = nil,
               completion: @escaping (Result<(format: AVAudioFormat, name: String?), Error>) -> Void)
    {
        _ = asked(start: ticket)
        queue.async {
            if let running = self.runningTicket, ticket < running {
                completion(.failure(Superseded()))
                return
            }
            self.runningTicket = ticket
            self.sessionNumber += 1
            self.keeper.sessionBegan()
            completion(Result { try self.startNow(device: device, sink: sink, lost: lost, until: until) })
        }
    }

    private func startNow(device: String?, sink: @escaping (AVAudioPCMBuffer) -> Void,
                          lost: @escaping () -> Void, fresh: Bool = false, until: Date? = nil) throws
        -> (format: AVAudioFormat, name: String?)
    {
        dispatchPrecondition(condition: .onQueue(queue))
        stopNow()
        inFlight = (device, sink, lost)
        deliveryLock.lock(); delivered = 0; signalled = false; deliveryLock.unlock()
        #if DEBUG
            if let stand {
                return try stand.start(device)
            }
        #endif
        if fresh {
            discard()
        }
        let target = try resolveTarget(device: device, logs: true)
        return try startEngine(target: target, sink: sink, until: until)
    }

    static func plannedTarget(device: String?) -> AudioDeviceID? {
        let devices = inputDevices()
        let wanted = device.flatMap { name in devices.first { $0.name == name }?.id }
        let lidClosed = Lid.isClosed() == true
        let headset = devices.map(\.id).first { isBluetooth($0) }
        guard case let .device(chosen) = choose(wanted: wanted, systemDefault: defaultInput(), writtenOff: [],
                                                builtIn: builtInInput(), lidClosed: lidClosed, headset: headset)
        else { return nil }
        return chosen ?? defaultInput()
    }

    private func resolveTarget(device: String?, logs: Bool) throws -> AudioDeviceID? {
        dispatchPrecondition(condition: .onQueue(queue))
        let devices = Self.inputDevices()
        let wanted = device.flatMap { name in devices.first { $0.name == name }?.id }
        if logs, device != nil, wanted == nil {
            Log.info("draft", ["speech": "input not found", "wanted": device ?? ""])
        }
        let systemDefault = Self.defaultInput()
        let lidClosed = Lid.isClosed() == true
        let machine = AudioKeeper.Machine(devices: devices.map(\.id), systemDefault: systemDefault,
                                          builtIn: Self.builtInInput(), lidClosed: lidClosed,
                                          isBluetooth: Self.isBluetooth)
        let (choice, forgotten) = keeper.choose(wanted: wanted, on: machine)
        if logs, let forgotten {
            Log.info("draft", ["speech": "inputs changed", "silence forgotten": forgotten])
        }
        let target: AudioDeviceID?
        switch choice {
        case let .off(why):
            if logs {
                Log.info("draft", ["speech": "input is off", "why": why])
            }
            throw InputOff(why: why)
        case let .device(chosen):
            target = chosen
        }
        if logs, let target, wanted == nil, target != systemDefault {
            Log.info("draft", ["speech": "default not read",
                               "was": systemDefault.flatMap(Self.name(of:)) ?? "none",
                               "reading": Self.name(of: target) ?? "unknown",
                               "lidClosed": lidClosed])
        }
        return target
    }

    private func startEngine(target: AudioDeviceID?, sink: @escaping (AVAudioPCMBuffer) -> Void,
                             until: Date? = nil) throws
        -> (format: AVAudioFormat, name: String?)
    {
        dispatchPrecondition(condition: .onQueue(queue))
        var attempt = 0
        var format = AVAudioFormat()
        let tick = currentTick()
        let device = target ?? Self.defaultInput()
        let radio = device.map(Self.isBluetooth) ?? false
        if radio, let device {
            let owed = Self.settleOwed(refusal: refusal, device: device,
                                       rate: Self.nominalRate(of: device), now: Moment.now.date)
            guard Self.mayBegin(owing: owed, until: until, now: Moment.now.date) else {
                throw NotBegun(owed: owed, remaining: until?.timeIntervalSinceNow ?? 0)
            }
            if Self.owesSettle(refusal: refusal.map { ($0.device, $0.at) }, device: device, now: Moment.now.date) {
                let stale = refusal?.rate
                refusal = nil
                try settle(device, from: stale, tick: tick)
            }
        }
        while true {
            let current = engine?.inputNode.inputFormat(forBus: 0)
            let stale = Self.engineIsStale(
                hasEngine: engine != nil, builtFor: engineDevice, target: target,
                attempt: attempt, deaf: keeper.deaf,
                nowReading: current.map { ($0.sampleRate, $0.channelCount) },
                builtReading: engineFormat,
            )
            if stale {
                discard(); _ = build(for: target)
            }
            guard let engine else { throw NSError(domain: "draft", code: 3) }
            let input = engine.inputNode
            format = input.inputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw NSError(domain: "draft", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: "the input has no usable format"])
            }
            // Small tap buffers: 4096 frames at 16 kHz holds a quarter second back from the recognizer.
            input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
                if let self {
                    deliveryLock.lock()
                    delivered += 1
                    if !signalled, Self.hasSignal(buffer) {
                        signalled = true
                    }
                    deliveryLock.unlock()
                }
                sink(buffer)
            }
            tapInstalled = true
            engine.prepare()
            let builtRate = engineFormat?.rate
            let failure: Error
            do {
                try engine.start()
                guard radio, let moved = Self.rateMoved(built: engineFormat, now: Self.reading(of: engine))
                else { break }
                Log.info("draft", ["speech": "engine started across the flip", "attempt": attempt + 1,
                                   "fromHz": Int(moved.from), "toHz": Int(moved.to)])
                failure = StaleRate(from: moved.from, to: moved.to)
            } catch {
                Log.info("draft", ["speech": "engine start failed", "attempt": attempt + 1,
                                   "error": "\(error)"])
                failure = error
            }
            discard()
            attempt += 1
            if attempt > 1 {
                if radio, let device {
                    refusal = (device, builtRate, Moment.now.date)
                }
                throw failure
            }
            if radio, let device {
                let owed = RateSettle.flipComing(from: builtRate, rate: Self.nominalRate(of: device))
                    ? RateSettle.deadline : 0
                guard Self.mayBegin(owing: owed, until: until, now: Moment.now.date) else {
                    refusal = (device, builtRate, Moment.now.date)
                    throw NotBegun(owed: owed, remaining: until?.timeIntervalSinceNow ?? 0)
                }
                try settle(device, from: builtRate, tick: tick)
            }
        }
        refusal = nil
        guard let engine else { throw NSError(domain: "draft", code: 3) }
        let input = engine.inputNode
        let name = input.audioUnit.flatMap(Self.device(of:)).flatMap(Self.name(of:))
        Log.info("draft", ["speech": "engine", "running": engine.isRunning,
                           "inHz": Int(input.inputFormat(forBus: 0).sampleRate),
                           "inCh": Int(input.inputFormat(forBus: 0).channelCount),
                           "voiceProcessing": input.isVoiceProcessingEnabled])
        keeper.started(running: engine.isRunning, at: Moment.now.date)
        watchForSilence(generation: engineGeneration)
        return (format, name)
    }

    private func watchForSilence(generation: Int) {
        let window = deafnessWindow
        // On the liveness clock, so a lid closed mid-draft does not fire the watch at wake.
        after(.seconds(window), on: queue, clock: Ambient.current.livenessClock) { [weak self] in
            guard let self else { return }
            let watching = engineGeneration == generation && inFlight != nil
                && engine?.isRunning == true
            guard case let .rebuild(charge) = keeper.windowClosed(
                watching: watching, signalled: watching && heardSignal(), device: engineDevice,
                roster: { Set(Self.inputDevices().map(\.id)) },
            ) else { return }
            logCharge(charge)
            Log.info("draft", ["speech": "engine heard nothing", "buffers": self.deliveredCount(),
                               "seconds": window, "rebuilds": self.keeper.rebuilds])
            rebuild(attempt: 1)
        }
    }

    private func logCharge(_ charge: AudioKeeper.Charge?) {
        guard let charge else { return }
        Log.info("draft", ["speech": "input heard nothing",
                           "input": Self.name(of: charge.device) ?? "unknown",
                           "windows": charge.windows,
                           "writtenOff": charge.writtenOff])
    }

    func pause() {
        queue.async {
            self.keeper.pause()
            self.engine?.pause()
        }
    }

    func resume() {
        queue.async {
            let changed = self.keeper.resume()
            guard self.tapInstalled, let engine = self.engine else { return }
            if changed, !engine.isRunning, !self.rebuildPending {
                self.rebuildPending = true
                self.restart(attempt: 1, session: self.sessionNumber)
                self.watchForSilence(generation: self.engineGeneration)
                return
            }
            Log.attempt("draft", ["speech": "engine did not restart after a pause"]) { try engine.start() }
            self.keeper.ran(running: engine.isRunning, at: Moment.now.date)
            self.watchForSilence(generation: self.engineGeneration)
        }
    }

    func prepare(device: String?) {
        queue.async {
            guard self.engine == nil else { return }
            let wanted = device.flatMap { name in Self.inputDevices().first { $0.name == name }?.id }
            _ = self.build(for: wanted ?? Self.defaultInput())
        }
    }

    /// Stop the engine fully: a paused graph keeps the device it had.
    func stop() {
        bumpTick()
        queue.async { self.stopNow() }
    }

    func stop(ticket: Int) {
        if !supersededByNewer(ticket) {
            bumpTick()
        }
        queue.async {
            guard self.runningTicket == ticket else { return }
            self.stopNow()
        }
    }

    private func stopNow() {
        dispatchPrecondition(condition: .onQueue(queue))
        logCharge(keeper.stopped(at: Moment.now.date, inFlight: inFlight != nil, hasEngine: engine != nil,
                                 signalled: heardSignal, window: { self.deafnessWindow },
                                 device: engineDevice, roster: { Set(Self.inputDevices().map(\.id)) }))
        inFlight = nil
        #if DEBUG
            stand?.stopped()
        #endif
        guard let engine else { return }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
    }
}

@available(macOS 26, *)
private actor AnalyzerBox {
    private let microphone: AudioInput
    private let bridge: BridgeMic
    private let micTicket: Int
    private var bridgeTicket: Int?
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var liveContinuation: AsyncStream<[Float]>.Continuation?
    private var results: Task<Void, Never>?
    private var feed: AudioFeed?
    private var format: AVAudioFormat?
    private var stopped = false
    private var starting = false

    private let held: HeldAudio
    private let liveEar: LiveEar?
    private var liveSession: Int?

    init(microphone: AudioInput, bridge: BridgeMic, held: HeldAudio, live: LiveEar? = nil) {
        self.microphone = microphone
        micTicket = microphone.reserveTicket()
        self.bridge = bridge
        self.held = held
        liveEar = live
    }

    private static let liveFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000,
                                                  channels: 1, interleaved: false)

    static func heard(_ text: AttributedString) -> Heard {
        var words: [Heard.Word] = []
        for run in text.runs {
            let piece = String(text[run.range].characters)
            var start: Double?, end: Double?
            if let range = run.audioTimeRange {
                if range.start.isNumeric {
                    start = range.start.seconds
                }
                if range.end.isNumeric {
                    end = range.end.seconds
                }
            }
            words.append(Heard.Word(piece, start: start, end: end, confidence: run.transcriptionConfidence))
        }
        return Heard(String(text.characters), words: words)
    }

    private static let options = SpeechAnalyzer.Options(priority: .userInitiated,
                                                        modelRetention: .processLifetime)

    static func warm() async {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else { return }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults],
                                            attributeOptions: [])
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else { return }
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: options)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        await Log.attempt("draft", ["speech": "warm-up could not prepare the analyzer"]) {
            try await analyzer.prepareToAnalyze(in: format)
        }
        await analyzer.cancelAndFinishNow()
        Log.info("draft", ["speech": "warm"])
    }

    func listen(input wanted: String?,
                stillWanted: @escaping @MainActor () -> Bool,
                onState: @escaping (SpeechState) -> Void,
                onLevel: @escaping (Float, Double) -> Void,
                onAlive: @escaping () -> Void,
                onVolatile: @escaping (String) -> Void,
                onSettled: @escaping (Heard) -> Void) async
    {
        let say: (SpeechState) -> Void = { state in
            Log.info("draft", ["speech": "\(state)"])
            Task { @MainActor in onState(state) }
        }
        Log.info("draft", ["speech": "start", "available": SpeechTranscriber.isAvailable,
                           "locale": Locale.current.identifier])
        let english = Locale.current.language.languageCode == .english
        if english, let liveEar, let id = await liveEar.begin() {
            liveSession = id
            Log.info("draft", ["speech": "live", "recognizer": "nemotron"])
        }
        if liveSession == nil {
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
                Log.info("draft", ["speech": "no supported locale"])
                say(.unavailable); return
            }
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                                reportingOptions: [.volatileResults, .fastResults],
                                                attributeOptions: [.audioTimeRange, .transcriptionConfidence])
            self.transcriber = transcriber

            let status = await AssetInventory.status(forModules: [transcriber])
            Log.info("draft", ["speech": "assets", "status": "\(status)"])
            if status == .unsupported {
                say(.unavailable); return
            }
            if status != .installed {
                say(.preparing(progress: 0))
                do {
                    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                        let progress = request.progress
                        try await withTaskScope(label: "speech.assets") { scope in
                            scope.fork(label: "speech.assets.progress") {
                                await recur(.fixed(.milliseconds(500)), label: "speech.assets.progress") { run in
                                    if run.number > 1 {
                                        say(.preparing(progress: progress.fractionCompleted))
                                    }
                                    return .continue
                                }
                            }
                            try await request.downloadAndInstall()
                        }
                        Log.info("draft", ["speech": "assets installed"])
                    } else {
                        Log.info("draft", ["speech": "no installation request offered"])
                    }
                } catch {
                    Log.info("draft", ["speech": "asset install failed", "error": "\(error)"])
                    say(.failed(SpeechState.modelNotInstalled)); return
                }
            }
        }

        Log.info("draft", ["speech": "asking for the microphone",
                           "status": AVCaptureDevice.authorizationStatus(for: .audio).rawValue])
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        Log.info("draft", ["speech": "microphone", "granted": granted])
        guard granted else { say(.denied); return }
        guard !stopped else { return }

        if let liveEar, let id = liveSession {
            await listenLive(liveEar, session: id, input: wanted, stillWanted: stillWanted, say: say,
                             onLevel: onLevel, onAlive: onAlive, onVolatile: onVolatile, onSettled: onSettled)
            return
        }
        guard let transcriber else { return }
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: Self.options)
        self.analyzer = analyzer
        var prepared: AVAudioFormat?
        do {
            prepared = try await SpeechStart.prepare {
                let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
                try await analyzer.prepareToAnalyze(in: format)
                return format
            }
        } catch {
            Log.info("draft", ["speech": "prepare failed", "error": "\(error)"])
            say(.failed("the recognizer could not start")); return
        }
        let format = prepared
        self.format = format

        results = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        let heard = Self.heard(result.text)
                        await MainActor.run { onSettled(heard) }
                    } else {
                        await MainActor.run { onVolatile(text) }
                    }
                }
            } catch {
                await self?.noteResultsEnded(error)
            }
        }

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(
            bufferingPolicy: .bufferingNewest(AudioFeed.backlogLimit),
        )
        self.continuation = continuation
        guard let outFormat = format else { say(.failed("the recognizer has no audio format")); return }
        do {
            try await SpeechStart.prepare {
                try await analyzer.start(inputSequence: stream)
            }
        } catch {
            Log.info("draft", ["speech": "analyzer start failed", "error": "\(error)"])
            say(.failed("the recognizer could not start")); return
        }
        guard !stopped else { return }
        await openMicrophone(outFormat: outFormat, yield: { continuation.yield(AnalyzerInput(buffer: $0)).queued(limit: AudioFeed.backlogLimit) },
                             input: wanted, stillWanted: stillWanted, say: say, onLevel: onLevel, onAlive: onAlive)
    }

    private func listenLive(_ live: LiveEar, session id: Int, input wanted: String?,
                            stillWanted: @escaping @MainActor () -> Bool,
                            say: @escaping (SpeechState) -> Void,
                            onLevel: @escaping (Float, Double) -> Void,
                            onAlive: @escaping () -> Void,
                            onVolatile: @escaping (String) -> Void,
                            onSettled: @escaping (Heard) -> Void) async
    {
        guard let outFormat = Self.liveFormat else { say(.failed("the recognizer has no audio format")); return }
        format = outFormat
        let (stream, continuation) = AsyncStream<[Float]>.makeStream(
            bufferingPolicy: .bufferingNewest(AudioFeed.backlogLimit),
        )
        liveContinuation = continuation
        results = Task {
            await live.hear(id, from: stream, onVolatile: onVolatile, onSettled: onSettled,
                            onLost: { Task { await self.liveLost(say: say) } })
        }
        guard !stopped else { return }
        await openMicrophone(outFormat: outFormat, yield: { buffer in
            guard let floats = buffer.floatChannelData else { return .waiting(0) }
            let samples = Array(UnsafeBufferPointer(start: floats[0], count: Int(buffer.frameLength)))
            return continuation.yield(samples).queued(limit: AudioFeed.backlogLimit)
        }, input: wanted, stillWanted: stillWanted, say: say, onLevel: onLevel, onAlive: onAlive)
    }

    private func openMicrophone(outFormat: AVAudioFormat, yield: @escaping (AVAudioPCMBuffer) -> Queued,
                                input wanted: String?,
                                stillWanted: @escaping @MainActor () -> Bool,
                                say: @escaping (SpeechState) -> Void,
                                onLevel: @escaping (Float, Double) -> Void,
                                onAlive: @escaping () -> Void) async
    {
        let feed = AudioFeed(outFormat: outFormat, yield: yield, held: held,
                             onLevel: onLevel, onAlive: onAlive)
        self.feed = feed
        let gate = Handover(push: { feed.push($0) })
        await openBridge(for: wanted, gate: gate, say: say)
        // A Bluetooth headset on its music profile fails the first start with -10868 during the switch to hands-free.
        let began = ContinuousClock.now
        starting = true
        defer { starting = false }
        var started: SpeechStart.Started?
        var wedged = false
        switch await SpeechStart.startLoop(
            began: began,
            start: { remaining in
                try await Self.startMicrophone(microphone, ticket: micTicket, device: wanted, within: remaining,
                                               stillWanted: stillWanted,
                                               lost: { [weak self] in Task { await self?.lost(gate: gate, say: say) } })
                { buffer in gate.fromHeadset(buffer) }
            },
            bridgeAgain: { gate.bridgeAgain() },
            stopped: { self.stopped },
            stopOwnBridge: { self.stopOwnBridge() },
            say: say,
        ) {
        case .ended: return
        case let .started(landed): started = landed
        case let .unstarted(refusedForWedge): wedged = refusedForWedge
        }
        guard let started else {
            switch gate.standing {
            case .headset:
                let input = AudioInput.plannedTarget(device: wanted).flatMap(AudioInput.name(of:))
                Log.info("draft", ["speech": "audio start timed out, but the input is heard",
                                   "input": input ?? "unknown"])
                say(.listening(input: input))
            case .bridge:
                Log.info("draft", ["speech": "headset did not start, the bridge keeps the take"])
            case .nothing:
                stopOwnBridge()
                microphone.stop(ticket: micTicket)
                say(SpeechStart.unstarted(wedged: wedged))
            }
            return
        }
        // Release the bridge at the headset's first buffer with signal: its link comes up silent before it comes up live.
        let input = started.name
        Log.info("draft", ["speech": "audio", "input": input ?? "unknown",
                           "hz": Int(started.format.sampleRate),
                           "channels": Int(started.format.channelCount)])
        guard !stopped else { microphone.stop(ticket: micTicket); return }
        say(.listening(input: input))
    }

    private func openBridge(for wanted: String?, gate: Handover, say: (SpeechState) -> Void) async {
        guard let (builtIn, target) = BridgeMic.plan(
            disabled: ProcessInfo.processInfo.environment["LODESTAR_NO_BRIDGE"] != nil,
            builtIn: AudioInput.builtInInput, lidClosed: Lid.isClosed,
            target: { AudioInput.plannedTarget(device: wanted) }, isBluetooth: AudioInput.isBluetooth,
        )
        else { return }
        let bridge = bridge
        let ticket = bridge.reserveTicket()
        bridgeTicket = ticket
        let opened = await (try? SpeechStart.openBridge {
            await withCheckedContinuation { continuation in
                bridge.start(device: builtIn, ticket: ticket, sink: { gate.fromBridge($0) }) {
                    continuation.resume(returning: $0)
                }
            }
        }) ?? false
        let headset = AudioInput.name(of: target) ?? "the headset"
        guard opened, !stopped else {
            stopOwnBridge()
            Log.info("draft", ["speech": "bridge did not open", "for": headset])
            return
        }
        gate.onHandover = { [bridge] ms in
            bridge.stop(ticket: ticket)
            Log.info("draft", ["speech": "bridge handed over", "to": headset, "ms": ms])
        }
        gate.openBridge()
        Log.info("draft", ["speech": "bridging", "on": AudioInput.name(of: builtIn) ?? "built-in", "for": headset])
        say(.listening(input: AudioInput.name(of: builtIn)))
    }

    private func liveLost(say: (SpeechState) -> Void) {
        guard !stopped else { return }
        say(.failed("the live recognizer was let go"))
    }

    private func lost(gate: Handover, say: (SpeechState) -> Void) {
        guard !stopped, !starting else { return }
        if gate.standing == .bridge {
            Log.info("draft", ["speech": "headset lost, the bridge keeps the take"])
            return
        }
        stopOwnBridge()
        say(.failed("the microphone stopped"))
    }

    private func stopOwnBridge() {
        if let bridgeTicket {
            bridge.stop(ticket: bridgeTicket)
        }
    }

    private static func startMicrophone(_ microphone: AudioInput, ticket: Int, device: String?, within seconds: TimeInterval,
                                        stillWanted: @escaping @MainActor () -> Bool,
                                        lost: @escaping () -> Void,
                                        sink: @escaping (AVAudioPCMBuffer) -> Void) async throws
        -> (format: AVAudioFormat, name: String?)
    {
        // Bounded: a CoreAudio queue wedged by a device transition never runs the completion.
        let until = Moment.now.date.addingTimeInterval(seconds)
        return try await SpeechStart.startAudio(within: seconds) {
            try await withCheckedThrowingContinuation { continuation in
                Task { @MainActor in
                    guard stillWanted() else {
                        continuation.resume(throwing: CancellationError()); return
                    }
                    microphone.start(device: device, ticket: ticket, sink: sink, lost: lost, until: until) { continuation.resume(with: $0) }
                }
            }
        }
    }

    func feed(file url: URL) async {
        guard let feed, !stopped else { return }
        guard let audio = try? AVAudioFile(forReading: url) else {
            Log.info("draft", ["speech": "audio file unreadable", "file": url.lastPathComponent])
            return
        }
        let sliceFrames = AVAudioFrameCount(audio.processingFormat.sampleRate / 10)
        let clock = Ambient.current.clock
        let wall = clock.now
        var streamed: AVAudioFramePosition = 0
        Log.info("draft", ["speech": "feeding file", "file": url.lastPathComponent,
                           "seconds": Int(Double(audio.length) / audio.processingFormat.sampleRate)])
        while streamed < audio.length, !stopped {
            guard let slice = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: sliceFrames),
                  (try? audio.read(into: slice, frameCount: sliceFrames)) != nil, slice.frameLength > 0 else { break }
            streamed += AVAudioFramePosition(slice.frameLength)
            feed.push(slice)
            let audioClock = Double(streamed) / audio.processingFormat.sampleRate
            let elapsed = wall.duration(to: clock.now)
            let ahead = audioClock - (Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
            if ahead > 0 {
                do { try await Ambient.sleep(for: .milliseconds(Int(ahead * 1000))) } catch { break }
            }
        }
        Log.info("draft", ["speech": "file fed"])
    }

    private func noteResultsEnded(_ error: Error) {
        if !stopped {
            Log.info("draft", ["speech": "results ended", "error": "\(error)"])
        }
    }

    func stop() async {
        stopped = true
        stopOwnBridge()
        if let feed {
            Log.info("draft", ["speech": "audio summary", "buffers": feed.buffers,
                               "dropped": feed.dropped,
                               "behindMs": Int(feed.behind * 1000),
                               "peakDb": Int(20 * log10(max(feed.peak, 1e-7)))])
        }
        continuation?.finish()
        continuation = nil
        liveContinuation?.finish()
        liveContinuation = nil
        if let analyzer {
            // abandoningAsyncAfter, not race: race awaits its cancelled loser, and a wedged recognizer never returns.
            let finished: Bool
            do {
                try await abandoningAsyncAfter(.milliseconds(700), label: "speech.finish", limit: 4) {
                    try? await analyzer.finalizeAndFinishThroughEndOfInput()
                }
                finished = true
            } catch {
                finished = false
            }
            if !finished {
                await analyzer.cancelAndFinishNow()
            }
        }
        if let results {
            await Log.attempt("draft", ["speech": "the results loop did not end within the bound, and is left to end"]) {
                try await abandoningAsyncAfter(.milliseconds(500), label: "speech.drain", limit: 4) {
                    await results.value
                }
            }
        }
        results?.cancel()
        results = nil
        analyzer = nil
        transcriber = nil
    }
}

// An AudioQueue, not AVAudioEngine: an engine on the built-in mic while a headset is default keeps 16 kHz and fails.
// stoic:allow(unchecked-sendable): `opened` and `openTicket` are touched only on `queue`, a serial queue (`start`, `pause`, `resume`, `stop` and `stop(ticket:)` all do their work inside `queue.async`, and `stopNow` is called only from there); `nextTicket` only under `ticketLock`; `opener` is a `let`
final class BridgeMic: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.vaccone.lodestar.audio.bridge", qos: .userInitiated)
    struct Opened {
        let pause: () -> Void
        let resume: () -> Void
        let stop: () -> Void
    }

    typealias Opener = (_ device: AudioDeviceID, _ queue: DispatchQueue,
                        _ sink: @escaping (AVAudioPCMBuffer) -> Void) -> Opened?
    private let opener: Opener
    private var opened: Opened?

    init(opener: @escaping Opener = BridgeMic.audioQueue) {
        self.opener = opener
    }

    static func plan(disabled: Bool, builtIn: () -> AudioDeviceID?, lidClosed: () -> Bool?,
                     target: () -> AudioDeviceID?, isBluetooth: (AudioDeviceID) -> Bool)
        -> (bridge: AudioDeviceID, target: AudioDeviceID)?
    {
        guard !disabled, let builtIn = builtIn(), lidClosed() == false,
              let target = target(), target != builtIn, isBluetooth(target) else { return nil }
        return (builtIn, target)
    }

    private var openTicket: Int?
    private let ticketLock = NSLock()
    private var nextTicket = 0

    func reserveTicket() -> Int {
        ticketLock.withLock {
            nextTicket += 1
            return nextTicket
        }
    }

    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000,
                                              channels: 1, interleaved: false)!
    private static let framesPerBuffer: UInt32 = 1024

    func start(device: AudioDeviceID, ticket: Int, sink: @escaping (AVAudioPCMBuffer) -> Void,
               completion: @escaping (Bool) -> Void)
    {
        queue.async {
            self.stopNow()
            guard let opened = self.opener(device, self.queue, sink) else { completion(false); return }
            self.opened = opened
            self.openTicket = ticket
            completion(true)
        }
    }

    static func audioQueue(device: AudioDeviceID, queue: DispatchQueue,
                           sink: @escaping (AVAudioPCMBuffer) -> Void) -> Opened?
    {
        guard var uid = Self.uid(of: device) else { return nil }
        var description = Self.format.streamDescription.pointee
        var made: AudioQueueRef?
        let status = AudioQueueNewInputWithDispatchQueue(&made, &description, 0, queue) { aq, raw, _, _, _ in
            let frames = raw.pointee.mAudioDataByteSize / UInt32(MemoryLayout<Float>.size)
            if frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: frames),
               let channel = buffer.floatChannelData?[0]
            {
                buffer.frameLength = frames
                channel.update(from: raw.pointee.mAudioData.assumingMemoryBound(to: Float.self), count: Int(frames))
                sink(buffer)
            }
            AudioQueueEnqueueBuffer(aq, raw, 0, nil)
        }
        guard status == noErr, let aq = made else { return nil }
        guard AudioQueueSetProperty(aq, kAudioQueueProperty_CurrentDevice, &uid,
                                    UInt32(MemoryLayout<CFString>.size)) == noErr
        else {
            AudioQueueDispose(aq, true); return nil
        }
        for _ in 0 ..< 3 {
            var buffer: AudioQueueBufferRef?
            AudioQueueAllocateBuffer(aq, Self.framesPerBuffer * UInt32(MemoryLayout<Float>.size), &buffer)
            if let buffer {
                AudioQueueEnqueueBuffer(aq, buffer, 0, nil)
            }
        }
        guard AudioQueueStart(aq, nil) == noErr else {
            AudioQueueDispose(aq, true); return nil
        }
        return Opened(pause: { AudioQueuePause(aq) }, resume: { AudioQueueStart(aq, nil) }, stop: {
            AudioQueueStop(aq, true)
            let address = UInt(bitPattern: aq)
            after(.seconds(AudioInput.retirement), on: queue) {
                if let aq = AudioQueueRef(bitPattern: address) {
                    AudioQueueDispose(aq, true)
                }
            }
        })
    }

    func pause() {
        queue.async { self.opened?.pause() }
    }

    func resume() {
        queue.async { self.opened?.resume() }
    }

    func stop() {
        queue.async { self.stopNow() }
    }

    func stop(ticket: Int) {
        queue.async {
            guard self.openTicket == ticket else { return }
            self.stopNow()
        }
    }

    private func stopNow() {
        guard let opened else { return }
        self.opened = nil
        openTicket = nil
        opened.stop()
    }

    #if DEBUG
        func drain() {
            queue.sync {}
        }
    #endif

    private static func uid(of device: AudioDeviceID) -> CFString? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue()
    }
}

// stoic:allow(unchecked-sendable): every mutable field (`bridging`, `bridgeOpen`, `headsetLive`, `handedOver`, `openedAt` and the handover callback) is read and written only under `lock`, and `push` is a `let` called only with `lock` held
final class Handover: @unchecked Sendable {
    private let lock = NSLock()
    private let push: (AVAudioPCMBuffer) -> Void
    private var bridging = false
    private var bridgeOpen = false
    private var headsetLive = false
    private var handedOver = false
    private var openedAt = ContinuousClock.now
    var onHandover: ((Int) -> Void)? {
        get { lock.withLock { handoverCallback } }
        set { lock.withLock { handoverCallback = newValue } }
    }

    private var handoverCallback: ((Int) -> Void)?

    init(push: @escaping (AVAudioPCMBuffer) -> Void) {
        self.push = push
    }

    func openBridge() {
        lock.withLock {
            bridgeOpen = true
            bridging = !headsetLive
            openedAt = ContinuousClock.now
        }
    }

    func bridgeAgain() {
        lock.withLock {
            guard bridgeOpen else { return }
            headsetLive = false
            bridging = true
        }
    }

    enum Standing: Equatable {
        case headset
        case bridge
        case nothing
    }

    var standing: Standing {
        lock.withLock {
            if headsetLive {
                return .headset
            }
            if bridgeOpen, !handedOver {
                return .bridge
            }
            return .nothing
        }
    }

    func fromBridge(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard bridging, !headsetLive else { return }
        push(buffer)
    }

    func fromHeadset(_ buffer: AVAudioPCMBuffer) {
        var handedAfter: Int?
        lock.lock()
        if !headsetLive, !bridging || AudioInput.hasSignal(buffer) {
            headsetLive = true
            if bridging {
                handedAfter = Int(openedAt.secondsElapsed * 1000)
                handedOver = true
            }
            bridging = false
        }
        if headsetLive {
            push(buffer)
        }
        lock.unlock()
        if let handedAfter {
            onHandover?(handedAfter)
        }
    }
}

@available(macOS 26, *)
// stoic:allow(unchecked-sendable): `alive`, `converter`, `inFormat` and `lastLevelAt` are written only by `push` (and the `meter` it calls), which is reached only through `Handover`, whose lock is held around every push of both microphones' taps, or by `feed(file:)`, which stands in for the taps; `buffers` and `peak` are behind `flow`; every other stored property is a `let`
private final class AudioFeed: @unchecked Sendable {
    private let outFormat: AVAudioFormat
    private let yield: (AVAudioPCMBuffer) -> Queued
    private let onLevel: (Float, Double) -> Void
    private let onAlive: () -> Void
    private var alive = false
    private var converter: AVAudioConverter?
    private var inFormat: AVAudioFormat?
    private var lastLevelAt: ContinuousClock.Instant?
    private struct Flow {
        var buffers = 0
        var peak: Float = 0
        var dropped = 0
        var behind = 0.0
    }

    private let flow = Mutex(Flow())
    var buffers: Int {
        flow.withLock { $0.buffers }
    }

    var peak: Float {
        flow.withLock { $0.peak }
    }

    var dropped: Int {
        flow.withLock { $0.dropped }
    }

    var behind: Double {
        flow.withLock { $0.behind }
    }

    static let backlogLimit = 4096

    private let held: HeldAudio

    init(outFormat: AVAudioFormat, yield: @escaping (AVAudioPCMBuffer) -> Queued, held: HeldAudio,
         onLevel: @escaping (Float, Double) -> Void, onAlive: @escaping () -> Void)
    {
        self.outFormat = outFormat
        self.yield = yield
        self.held = held
        self.onLevel = onLevel
        self.onAlive = onAlive
    }

    func push(_ buffer: AVAudioPCMBuffer) {
        flow.withLock { $0.buffers += 1 }
        meter(buffer)
        if converter == nil || inFormat != buffer.format {
            inFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: outFormat)
        }
        guard let converter else { return }
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow; return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        if error == nil, out.frameLength > 0 {
            switch yield(out) {
            case .dropped:
                let first = flow.withLock { flow in
                    flow.dropped += 1
                    return flow.dropped == 1
                }
                if first {
                    Log.info("draft", ["speech": "the recognizer is behind", "backlog": Self.backlogLimit])
                }
            case let .waiting(buffers):
                let seconds = Double(buffers) * Double(out.frameLength) / outFormat.sampleRate
                flow.withLock { $0.behind = max($0.behind, seconds) }
            }
            hold(out)
        }
    }

    private func hold(_ buffer: AVAudioPCMBuffer) {
        let count = Int(buffer.frameLength)
        if let floats = buffer.floatChannelData {
            held.append(UnsafeBufferPointer(start: floats[0], count: count), rate: outFormat.sampleRate)
        } else if let ints = buffer.int16ChannelData {
            held.append(UnsafeBufferPointer(start: ints[0], count: count).map { Float($0) / 32768 },
                        rate: outFormat.sampleRate)
        }
    }

    private func meter(_ buffer: AVAudioPCMBuffer) {
        let now = ContinuousClock.now
        guard !alive || lastLevelAt.map({ $0.duration(to: now) > .milliseconds(100) }) ?? true, let data = buffer.floatChannelData,
              buffer.frameLength > 0 else { return }
        let samples = UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
        var sum: Float = 0
        for sample in samples {
            sum += sample * sample
        }
        let rms = (sum / Float(samples.count)).squareRoot()
        if !alive, rms > 1e-5 {
            alive = true
            DispatchQueue.main.async { self.onAlive() }
        }
        guard lastLevelAt.map({ $0.duration(to: now) > .milliseconds(100) }) ?? true else { return }
        lastLevelAt = now
        let db = 20 * log10(max(rms, 1e-7))
        let level = max(0, min(1, (db + 55) / 45))
        flow.withLock { $0.peak = max($0.peak, rms) }
        DispatchQueue.main.async { self.onLevel(level, Double(db)) }
    }
}

enum Queued: Equatable {
    case dropped
    case waiting(Int)
}

extension AsyncStream.Continuation.YieldResult {
    func queued(limit: Int) -> Queued {
        switch self {
        case .dropped: .dropped
        case let .enqueued(remaining): .waiting(limit - remaining)
        case .terminated: .waiting(0)
        @unknown default: .waiting(0)
        }
    }
}
