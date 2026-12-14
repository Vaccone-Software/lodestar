import Foundation
import IOKit.hid
import LodestarCore

package final class KeyboardListener {
    private let report: (UInt32, Double, IOHIDDevice) -> Void
    private var manager: IOHIDManager?
    private var thread: Thread?
    private var runLoop: CFRunLoop?

    package init(report: @escaping (UInt32, Double, IOHIDDevice) -> Void) {
        self.report = report
    }

    var isListening: Bool {
        manager != nil
    }

    package func start() -> Bool {
        guard manager == nil else { return true }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching = [kHIDUsage_GD_Keyboard, kHIDUsage_GD_Keypad].map {
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: $0] as CFDictionary
        } as CFArray
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching)
        IOHIDManagerSetInputValueMatching(manager, [kIOHIDElementUsagePageKey: kHIDPage_KeyboardOrKeypad] as CFDictionary)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            Log.info("health: keyboards", ["listening": false, "why": "not permitted"])
            return false
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
            guard let context else { return }
            Unmanaged<KeyboardListener>.fromOpaque(context).takeUnretainedValue().received(value)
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
        thread.name = "lodestar.keyboards"
        thread.qualityOfService = .userInitiated
        thread.start()
        self.thread = thread
        _ = ready.wait(timeout: .now() + 1)
        Log.info("health: keyboards", ["listening": true])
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
    }

    deinit { stop() }

    private func received(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_KeyboardOrKeypad),
              IOHIDValueGetIntegerValue(value) == 1 else { return }
        let usage = IOHIDElementGetUsage(element)
        report(usage, EventTime.nanoseconds(ticks: IOHIDValueGetTimeStamp(value)), IOHIDElementGetDevice(element))
    }
}
