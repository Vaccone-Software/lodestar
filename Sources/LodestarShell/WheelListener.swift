import Foundation
import IOKit.hid
import LodestarConfig
import LodestarCore

package final class WheelListener {
    private let report: (String, UInt64) -> Void
    private let described: (String, String) -> Void
    private var manager: IOHIDManager?
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    /// The device is retained so its address, the dictionary key, is never reused.
    private struct Identity {
        let device: IOHIDDevice
        let id: String
        let name: String
        let virtual: Bool
    }

    private var identities: [UnsafeMutableRawPointer: Identity] = [:]
    private let identityLock = NSLock()

    var canOpen: () -> Bool = { !TestRun.active }

    package init(report: @escaping (String, UInt64) -> Void, described: @escaping (String, String) -> Void) {
        self.report = report
        self.described = described
    }

    package var isListening: Bool {
        manager != nil
    }

    package func start() -> Bool {
        guard manager == nil else { return true }
        guard canOpen() else { return false }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching = [kHIDUsage_GD_Mouse, kHIDUsage_GD_Pointer].map {
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: $0] as CFDictionary
        } as CFArray
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching)
        IOHIDManagerSetInputValueMatching(manager, [kIOHIDElementUsagePageKey: kHIDPage_GenericDesktop,
                                                    kIOHIDElementUsageKey: kHIDUsage_GD_Wheel] as CFDictionary)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            Log.info("mice: wheels", ["listening": false, "why": "not permitted"])
            return false
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        // Registered before scheduling, so the callback also fires for devices already attached.
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            _ = Unmanaged<WheelListener>.fromOpaque(context).takeUnretainedValue().identity(of: device)
        }, context)
        IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
            guard let context else { return }
            Unmanaged<WheelListener>.fromOpaque(context).takeUnretainedValue().received(value)
        }, context)
        self.manager = manager
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            guard let self, let manager = self.manager else { ready.signal(); return }
            runLoop = CFRunLoopGetCurrent()
            IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "lodestar.wheels"
        thread.qualityOfService = .userInteractive
        thread.start()
        self.thread = thread
        _ = ready.wait(timeout: .now() + 1)
        Log.info("mice: wheels", ["listening": true])
        return true
    }

    package func stop() {
        guard let manager else { return }
        if let runLoop {
            IOHIDManagerUnscheduleFromRunLoop(manager, runLoop, CFRunLoopMode.defaultMode.rawValue)
            CFRunLoopStop(runLoop)
        }
        IOHIDManagerRegisterInputValueCallback(manager, nil, nil)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = nil
        runLoop = nil
        thread = nil
        identityLock.withLock { identities = [:] }
        Log.info("mice: wheels", ["listening": false])
    }

    deinit { stop() }

    private func received(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard MouseScroll.isVerticalWheel(page: IOHIDElementGetUsagePage(element), usage: IOHIDElementGetUsage(element)),
              IOHIDValueGetIntegerValue(value) != 0 else { return }
        let identity = identity(of: IOHIDElementGetDevice(element))
        guard !identity.virtual else { return }
        report(identity.id, UInt64(max(0, EventTime.nanoseconds(ticks: IOHIDValueGetTimeStamp(value)))))
    }

    private func identity(of device: IOHIDDevice) -> Identity {
        let key = Unmanaged.passUnretained(device).toOpaque()
        if let known = identityLock.withLock({ identities[key] }) {
            return known
        }
        let named = DeviceRoster.describe(device)
        let made = Identity(device: device, id: named.id, name: named.name, virtual: DeviceRoster.isVirtual(device))
        identityLock.withLock { identities[key] = made }
        if !made.virtual {
            described(made.id, made.name)
        }
        return made
    }
}
