import AppKit
import CoreAudio
import LodestarCore
import LodestarShell
import LodestarWindows
import Stoic
import Synchronization

package final class PlaybackPause {
    package struct World {
        var sharedRoute: (String?, @escaping (Bool) -> Void) -> Void
        var pausePlaying: (@escaping ([String]) -> Void) -> Void
        var resumePlayers: ([String], @escaping ([String]) -> Void) -> Void
        var audibleTabs: (@escaping (Int) -> Void) -> Void
        var pressPlayPause: () -> Void
        var outputRate: (@escaping (Double) -> Void) -> Void
        var watchRate: (@escaping (Double) -> Void) -> () -> Void

        static let live: World = {
            let queue = DispatchQueue(label: "com.vaccone.lodestar.playback")
            return World(
                sharedRoute: { input, done in
                    queue.async {
                        let shared = SystemAudio.sharedBluetoothRoute(input: input)
                        DispatchQueue.main.async { done(shared) }
                    }
                },
                pausePlaying: { done in
                    queue.async {
                        let playing = Players.playing()
                        playing.forEach(Players.pause)
                        DispatchQueue.main.async { done(playing) }
                    }
                },
                resumePlayers: { owed, done in
                    queue.async {
                        let played = owed.filter { !Players.isPlaying($0) }
                        played.forEach(Players.play)
                        DispatchQueue.main.async { done(played) }
                    }
                },
                audibleTabs: { done in
                    queue.async {
                        let audible = BrowserTabs.audibleCount()
                        DispatchQueue.main.async { done(audible) }
                    }
                },
                pressPlayPause: MediaKey.pressPlayPause,
                outputRate: { done in
                    queue.async {
                        let rate = SystemAudio.outputRate() ?? 0
                        DispatchQueue.main.async { done(rate) }
                    }
                },
                watchRate: SystemAudio.watchOutputRate,
            )
        }()
    }

    static let resumeBackstop: TimeInterval = 3.0
    /// Hands-free profiles run at 8 to 24 kHz; a rate at or above this is a music profile again.
    static let musicRate: Double = 32000
    // A browser tab's Audio playing label outlives the sound by about three seconds.
    static let tabCheck: TimeInterval = 4.0
    static let playerCheck: TimeInterval = 1.0

    private enum Owed {
        case players([String])
        case tab(left: Int)
    }

    private enum State {
        case idle
        case asking
        case pressed(audible: Int)
        case paused(Owed)
    }

    private let world: World
    private let clock: Clock
    private var state: State = .idle
    private var draftOpen = false
    private var pressedThisDraft = false
    private var tabCheckWork: DispatchWorkItem?
    private var askedInput: String?
    private var newerInput: String??
    private var backstop: DispatchWorkItem?
    private var stopWatching: (() -> Void)?

    package init(world: World = .live, clock: Clock = .live) {
        self.world = world
        self.clock = clock
    }

    func dictationBegan(input: String?) {
        draftOpen = true
        switch state {
        case .paused:
            cancelResume()
        case .asking:
            if input != askedInput {
                newerInput = .some(input)
            }
        case .pressed:
            break
        case .idle:
            ask(input)
        }
    }

    private func ask(_ input: String?) {
        state = .asking
        askedInput = input
        newerInput = nil
        world.sharedRoute(input) { [weak self] shared in self?.routeAnswered(shared) }
    }

    private func routeAnswered(_ shared: Bool) {
        guard case .asking = state else { return }
        guard draftOpen else {
            state = .idle
            return
        }
        guard shared else {
            if let newer = newerInput, draftOpen {
                ask(newer)
                return
            }
            state = .idle
            Log.info("draft", ["playback": "no shared radio"])
            return
        }
        world.pausePlaying { [weak self] paused in self?.pausedPlayers(paused) }
    }

    func dictationEnded() {
        draftOpen = false
        pressedThisDraft = false
        guard case .paused = state else { return }
        beginResume()
    }

    private func pausedPlayers(_ players: [String]) {
        guard case .asking = state else { return }
        guard !players.isEmpty else {
            world.audibleTabs { [weak self] audible in self?.tabsAnswered(audible) }
            return
        }
        state = .paused(.players(players))
        Log.info("draft", ["playback": "paused", "players": players.joined(separator: " ")])
        if !draftOpen {
            beginResume()
        }
    }

    private func tabsAnswered(_ audible: Int) {
        guard case .asking = state else { return }
        guard draftOpen else {
            state = .idle
            return
        }
        guard audible > 0, !pressedThisDraft else {
            state = .idle
            Log.info("draft", ["playback": "nothing playing"])
            return
        }
        state = .pressed(audible: audible)
        pressedThisDraft = true
        world.pressPlayPause()
        Log.info("draft", ["playback": "pressed", "audible": "\(audible)"])
        clock.after(Self.playerCheck, DispatchWorkItem { [weak self] in self?.askPlayersAfterPress {} })
        let work = DispatchWorkItem { [weak self] in self?.checkPress() }
        tabCheckWork = work
        clock.after(Self.tabCheck, work)
    }

    private func askPlayersAfterPress(otherwise: @escaping () -> Void) {
        guard case .pressed = state else { return }
        world.pausePlaying { [weak self] strays in
            guard let self, case .pressed = self.state else { return }
            guard strays.isEmpty else {
                state = .idle
                tabCheckWork?.cancel()
                tabCheckWork = nil
                Log.info("draft", ["playback": "press reached a player",
                                   "players": strays.joined(separator: " ")])
                return
            }
            otherwise()
        }
    }

    private func checkPress() {
        tabCheckWork = nil
        askPlayersAfterPress { [weak self] in
            self?.world.audibleTabs { [weak self] audible in self?.tabsChecked(audible) }
        }
    }

    private func tabsChecked(_ audible: Int) {
        guard case let .pressed(before) = state else { return }
        guard audible < before else {
            state = .idle
            world.pressPlayPause()
            Log.info("draft", ["playback": "press undone", "audible": "\(audible)"])
            return
        }
        state = .paused(.tab(left: audible))
        Log.info("draft", ["playback": "paused", "players": "browser"])
        if !draftOpen {
            beginResume()
        }
    }

    private func beginResume() {
        world.outputRate { [weak self] rate in
            guard let self, case .paused = self.state, !self.draftOpen else { return }
            if rate >= Self.musicRate {
                resume(); return
            }
            cancelResume()
            stopWatching = world.watchRate { [weak self] rate in
                guard rate >= Self.musicRate else { return }
                self?.resume()
            }
            let work = DispatchWorkItem { [weak self] in self?.resume() }
            backstop = work
            clock.after(Self.resumeBackstop, work)
        }
    }

    private func resume() {
        guard case let .paused(owed) = state else { return }
        cancelResume()
        switch owed {
        case let .players(players):
            state = .idle
            world.resumePlayers(players) { played in
                Log.info("draft", ["playback": played.isEmpty ? "resumed by hand" : "resumed",
                                   "players": played.joined(separator: " ")])
            }
        case let .tab(left):
            world.audibleTabs { [weak self] audible in
                guard let self, case .paused(.tab) = self.state, !self.draftOpen else { return }
                state = .idle
                let byHand = audible > left
                if !byHand {
                    world.pressPlayPause()
                }
                Log.info("draft", ["playback": byHand ? "resumed by hand" : "resumed", "players": "browser"])
            }
        }
    }

    private func cancelResume() {
        stopWatching?()
        stopWatching = nil
        backstop?.cancel()
        backstop = nil
    }
}

/// A player that is not running is never sent script, which would launch it; Apple Events wait minutes.
enum Players {
    static let known = ["com.apple.Music", "com.spotify.client"]

    static let deadline: TimeInterval = 2
    static let slots = 2

    enum Reply: Sendable, Equatable {
        case answer(String?)
        case failed(String)
    }

    private struct Seams {
        var clock: AnyClock?
        var send: @Sendable (String) -> Reply = Players.run
    }

    private static let seams = Mutex(Seams())

    static var clock: AnyClock? {
        get { seams.withLock { $0.clock } }
        set { seams.withLock { $0.clock = newValue } }
    }

    static var send: @Sendable (String) -> Reply {
        get { seams.withLock { $0.send } }
        set { seams.withLock { $0.send = newValue } }
    }

    static func playing() -> [String] {
        known.filter { isPlaying($0) }
    }

    static func isPlaying(_ id: String) -> Bool {
        running(id) && ask("player state as string", of: id) == "playing"
    }

    static func pause(_ id: String) {
        guard running(id) else { return }
        _ = ask("pause", of: id)
    }

    static func play(_ id: String) {
        guard running(id) else { return }
        _ = ask("play", of: id)
    }

    private static func running(_ id: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    static func ask(_ body: String, of id: String) -> String? {
        let source = "tell application id \"\(id)\" to \(body)"
        let send = send
        guard let reply = BoundedCall.blocking(deadline, label: "player.\(id)", limit: slots, clock: clock,
                                               qos: .userInitiated, { send(source) })
        else {
            Log.info("draft", ["playback": "no answer", "player": id, "asked": body,
                               "deadline": "\(deadline)"])
            return nil
        }
        switch reply {
        case let .answer(answer):
            return answer
        case let .failed(message):
            Log.info("draft", ["playback": "script error", "player": id, "error": message])
            return nil
        }
    }

    private static let run: @Sendable (String) -> Reply = { source in
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            return .failed("\(error[NSAppleScript.errorMessage] ?? error)")
        }
        return .answer(result?.stringValue)
    }
}

enum BrowserTabs {
    static let known = ["com.brave.Browser", "com.google.Chrome"]
    static let audibleLabel = " - Audio playing"
    private static let nodeLimit = 3000

    static func isAudible(_ name: String) -> Bool {
        name.contains(audibleLabel)
    }

    static func audibleCount() -> Int {
        known.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .reduce(0) { $0 + audibleCount(in: AXUIElementCreateApplication($1.processIdentifier)) }
    }

    private static func audibleCount(in app: AXUIElement) -> Int {
        var audible = 0
        var nodes = 0
        func walk(_ element: AXUIElement, inStrip: Bool) {
            nodes += 1
            guard nodes < nodeLimit else { return }
            let role = AX.string(element, kAXRoleAttribute)
            if role == "AXWebArea" {
                return
            }
            if inStrip, role == kAXRadioButtonRole {
                let names = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { AX.string(element, $0) }
                if names.contains(where: isAudible) {
                    audible += 1
                }
                return
            }
            for child in AX.elements(element, kAXChildrenAttribute) ?? [] {
                walk(child, inStrip: inStrip || role == kAXTabGroupRole)
            }
        }
        for window in AX.elements(app, kAXWindowsAttribute) ?? [] {
            walk(window, inStrip: false)
        }
        return audible
    }
}

enum MediaKey {
    private static let playPause = 16 // NX_KEYTYPE_PLAY
    private static let subtype: Int16 = 8 // NX_SUBTYPE_AUX_CONTROL_BUTTONS

    static func pressPlayPause() {
        for state in [0xA, 0xB] { // key down, key up
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                           modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                                           timestamp: 0, windowNumber: 0, context: nil, subtype: subtype,
                                           data1: (playPause << 16) | (state << 8), data2: -1)
            SystemEvents.post(event?.cgEvent, tap: .cghidEventTap)
        }
    }
}

enum SystemAudio {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress
    {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func readU32(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> UInt32? {
        var address = address
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func readDouble(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Double? {
        var address = address
        var value = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func readString(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> String? {
        var address = address
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let string = value?.takeRetainedValue() else { return nil }
        return string as String
    }

    static func defaultOutput() -> AudioDeviceID? {
        guard let id = readU32(system, address(kAudioHardwarePropertyDefaultOutputDevice)),
              id != kAudioObjectUnknown else { return nil }
        return AudioDeviceID(id)
    }

    private static func transport(_ id: AudioDeviceID) -> UInt32? {
        readU32(id, address(kAudioDevicePropertyTransportType))
    }

    private static func bluetooth(_ id: AudioDeviceID) -> Bool {
        let transport = transport(id)
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// One Bluetooth radio is two devices whose UIDs share the root before the last colon.
    private static func uidRoot(_ id: AudioDeviceID) -> String? {
        guard let uid = readString(id, address(kAudioDevicePropertyDeviceUID)) else { return nil }
        guard let colon = uid.lastIndex(of: ":") else { return uid }
        return String(uid[..<colon])
    }

    static func sharedBluetoothRoute(input name: String?) -> Bool {
        var wanted = name.flatMap { name in AudioInput.inputDevices().first { $0.name == name }?.id }
        // An engine on the system default reports a private aggregate device; it stands for the default input.
        if let id = wanted, transport(id) == kAudioDeviceTransportTypeAggregate {
            wanted = nil
        }
        guard let input = wanted ?? AudioInput.defaultInput(),
              let output = defaultOutput(),
              bluetooth(input), bluetooth(output),
              let inRoot = uidRoot(input), let outRoot = uidRoot(output) else { return false }
        return inRoot == outRoot
    }

    static func outputRate() -> Double? {
        guard let output = defaultOutput() else { return nil }
        return readDouble(output, address(kAudioDevicePropertyNominalSampleRate))
    }

    private static let listenerQueue = DispatchQueue(label: "com.vaccone.lodestar.playback-rate",
                                                     qos: .utility)

    static func watchOutputRate(_ onChange: @escaping (Double) -> Void) -> () -> Void {
        final class Watch {
            var device: AudioDeviceID?
            var block: AudioObjectPropertyListenerBlock?
            var cancelled = false
        }
        let watch = Watch()
        listenerQueue.async {
            guard !watch.cancelled, let device = defaultOutput() else { return }
            var listenAddress = address(kAudioDevicePropertyNominalSampleRate)
            let block: AudioObjectPropertyListenerBlock = { _, _ in
                let rate = readDouble(device, address(kAudioDevicePropertyNominalSampleRate)) ?? 0
                DispatchQueue.main.async { onChange(rate) }
            }
            AudioObjectAddPropertyListenerBlock(device, &listenAddress, listenerQueue, block)
            watch.device = device
            watch.block = block
        }
        return {
            listenerQueue.async {
                watch.cancelled = true
                guard let device = watch.device, let block = watch.block else { return }
                var removeAddress = address(kAudioDevicePropertyNominalSampleRate)
                AudioObjectRemovePropertyListenerBlock(device, &removeAddress, listenerQueue, block)
                watch.block = nil
            }
        }
    }
}
