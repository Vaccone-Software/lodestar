import CoreAudio
import Foundation

struct AudioKeeper {
    private(set) var deaf = false
    private(set) var runningSince: Date?
    private(set) var rebuilds = 0
    private(set) var silentWindows: [AudioDeviceID: Int] = [:]
    private(set) var silentRoster: Set<AudioDeviceID> = []
    private(set) var isPaused = false
    private var changedWhilePaused = false

    struct Charge: Equatable {
        let device: AudioDeviceID
        let windows: Int
        let writtenOff: Bool
    }

    mutating func sessionBegan() {
        rebuilds = 0
    }

    mutating func started(running: Bool, at now: Date) {
        deaf = false
        isPaused = false
        changedWhilePaused = false
        runningSince = running ? now : nil
    }

    mutating func ran(running: Bool, at now: Date) {
        runningSince = running ? now : nil
    }

    mutating func pause() {
        isPaused = true
        runningSince = nil
    }

    mutating func resume() -> Bool {
        defer {
            isPaused = false
            changedWhilePaused = false
        }
        return changedWhilePaused
    }

    mutating func changed() -> Bool {
        guard isPaused else { return true }
        changedWhilePaused = true
        return false
    }

    mutating func mayRebuild() -> Bool {
        guard rebuilds < AudioInput.rebuildCap else { return false }
        rebuilds += 1
        return true
    }

    enum Verdict: Equatable {
        case keep
        case rebuild(Charge?)
    }

    mutating func windowClosed(watching: Bool, signalled: Bool, device: AudioDeviceID?,
                               roster: () -> Set<AudioDeviceID>) -> Verdict
    {
        guard watching, !signalled else { return .keep }
        deaf = true
        runningSince = nil
        return .rebuild(device.map { charge($0, roster: roster()) })
    }

    mutating func stopped(at now: Date, inFlight: Bool, hasEngine: Bool, signalled: () -> Bool,
                          window: () -> TimeInterval, device: AudioDeviceID?,
                          roster: () -> Set<AudioDeviceID>) -> Charge?
    {
        let ran = runningSince.map { now.timeIntervalSince($0) }
        runningSince = nil
        isPaused = false
        changedWhilePaused = false
        guard inFlight, hasEngine,
              AudioInput.indicts(ranFor: ran, signalled: signalled(), window: window()) else { return nil }
        deaf = true
        return device.map { charge($0, roster: roster()) }
    }

    mutating func charge(_ device: AudioDeviceID, roster: Set<AudioDeviceID>) -> Charge {
        silentWindows[device, default: 0] += 1
        silentRoster = roster
        let windows = silentWindows[device] ?? 0
        return Charge(device: device, windows: windows, writtenOff: windows >= AudioInput.windowsToWriteOff)
    }

    mutating func writtenOff(roster: Set<AudioDeviceID>) -> (devices: Set<AudioDeviceID>, forgotten: Int?) {
        var forgotten: Int?
        if !silentWindows.isEmpty, !AudioInput.writeOffHolds(roster: roster, chargedUnder: silentRoster) {
            forgotten = silentWindows.count
            silentWindows = [:]
        }
        let devices = Set(silentWindows.filter { $0.value >= AudioInput.windowsToWriteOff }.map(\.key))
        return (devices, forgotten)
    }

    struct Machine {
        var devices: [AudioDeviceID]
        var systemDefault: AudioDeviceID?
        var builtIn: AudioDeviceID?
        var lidClosed: Bool
        var isBluetooth: (AudioDeviceID) -> Bool
    }

    mutating func choose(wanted: AudioDeviceID?, on machine: Machine)
        -> (choice: AudioInput.Choice, forgotten: Int?)
    {
        let (writtenOff, forgotten) = self.writtenOff(roster: Set(machine.devices))
        let headset = machine.devices.first { !writtenOff.contains($0) && machine.isBluetooth($0) }
        let choice = AudioInput.choose(wanted: wanted, systemDefault: machine.systemDefault,
                                       writtenOff: writtenOff, builtIn: machine.builtIn,
                                       lidClosed: machine.lidClosed, headset: headset)
        return (choice, forgotten)
    }
}
