import AppKit
import CoreAudio
import LodestarCore
import Stoic
import StoicTime

final class Presenting {
    static let interval: TimeInterval = 5

    var meetingInProgress: () -> Bool = { false }
    var onChange: ((Bool) -> Void)?

    private(set) var isOn = false
    private var timer: Task<Void, Never>?
    private var microphoneSince: Date?
    private var reportedCeiling = false

    func start() {
        sample()
        timer?.cancel()
        timer = onMain(every: .seconds(Self.interval), label: "presenting.sample") { [weak self] in
            guard let self else { return true }
            sample()
            return false
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private static let senses = DispatchQueue(label: "com.vaccone.lodestar.presenting", qos: .utility)

    private func sample() {
        let calendar = meetingInProgress()
        Self.senses.async { [weak self] in
            let open = Microphone.isInUse()
            DispatchQueue.main.async { self?.apply(calendar: calendar, microphoneOpen: open) }
        }
    }

    private func apply(calendar: Bool, microphoneOpen open: Bool) {
        let clock = Moment.now.date
        if open {
            microphoneSince = microphoneSince ?? clock
        } else {
            microphoneSince = nil
            reportedCeiling = false
        }
        let microphone = Presence.microphoneHolds(openSince: microphoneSince, now: clock)
        if open, !microphone, !reportedCeiling {
            reportedCeiling = true
            Log.info("presenting", ["microphone": "open past the ceiling — no longer holding"])
        }

        let now = calendar || microphone
        guard now != isOn else { return }
        isOn = now
        Log.info("presenting", ["on": now, "calendar": calendar,
                                "microphone": microphone])
        onChange?(now)
    }
}

enum Microphone {
    static func isInUse() -> Bool {
        guard let device = defaultInputDevice() else { return false }
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running)
        guard status == noErr else { return false }
        return running != 0
    }

    private static func defaultInputDevice() -> AudioObjectID? {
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
}
