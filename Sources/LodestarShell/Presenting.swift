import AppKit
import CoreAudio
import LodestarCore
import LodestarWindows
import Stoic
import StoicTime

package final class Presenting {
    static let interval: TimeInterval = 30

    package var meetingInProgress: () -> Bool = { false }
    package var onChange: ((Bool) -> Void)?

    package private(set) var isOn = false
    private var timer: Task<Void, Never>?
    private var microphoneSince: Date?
    private var reportedCeiling = false
    private var defaultListener: AudioObjectPropertyListenerBlock?
    private var watchedDevice: AudioObjectID = kAudioObjectUnknown
    private var runningListener: AudioObjectPropertyListenerBlock?

    package init() {}

    package func start() {
        installAudioListeners()
        sample()
        timer?.cancel()
        timer = onMain(every: .seconds(Self.interval), label: "presenting.sample") { [weak self] in
            guard let self else { return true }
            if !SessionActivity.shared.isQuiet {
                sample()
            }
            return false
        }
    }

    package func stop() {
        timer?.cancel()
        timer = nil
        removeAudioListeners()
    }

    deinit {
        removeAudioListeners()
    }

    private func installAudioListeners() {
        guard defaultListener == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, self.defaultListener != nil else { return }
                self.watchDefaultInputDevice()
                self.sample()
            }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, Self.senses, block) == noErr {
            defaultListener = block
        }
        watchDefaultInputDevice()
    }

    private func watchDefaultInputDevice() {
        removeRunningListener()
        guard let device = Microphone.defaultInputDevice() else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, self.runningListener != nil else { return }
                self.sample()
            }
        }
        if AudioObjectAddPropertyListenerBlock(device, &address, Self.senses, block) == noErr {
            watchedDevice = device
            runningListener = block
        }
    }

    private func removeRunningListener() {
        guard watchedDevice != kAudioObjectUnknown, let runningListener else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        AudioObjectRemovePropertyListenerBlock(watchedDevice, &address, Self.senses, runningListener)
        watchedDevice = kAudioObjectUnknown
        self.runningListener = nil
    }

    private func removeAudioListeners() {
        removeRunningListener()
        if let defaultListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain,
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, Self.senses, defaultListener)
            self.defaultListener = nil
        }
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

    static func defaultInputDevice() -> AudioObjectID? {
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
