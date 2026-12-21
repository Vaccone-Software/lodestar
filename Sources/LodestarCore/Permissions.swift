import ApplicationServices
import Darwin
import IOKit.hid
import Synchronization

public enum Permissions {
    public static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    private static let trustSeen = Atomic(false)

    public static var hasBeenTrusted: Bool {
        if trustSeen.load(ordering: .relaxed) {
            return true
        }
        guard isTrusted else { return false }
        trustSeen.store(true, ordering: .relaxed)
        return true
    }

    @discardableResult
    public static func requestIfNeeded() -> Bool {
        let key = "AXTrustedCheckOptionPrompt"
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    public static var canListenToKeyboards: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    @discardableResult
    public static func requestKeyboardListening() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    private static let macOSAdminGroup: gid_t = 80

    public static var isAdministrator: Bool {
        isAdministrator(groups: currentGroups())
    }

    static func isAdministrator(groups: [gid_t]) -> Bool {
        groups.contains(macOSAdminGroup)
    }

    private static func currentGroups() -> [gid_t] {
        let count = getgroups(0, nil)
        guard count > 0 else { return [] }
        var groups = [gid_t](repeating: 0, count: Int(count))
        let filled = getgroups(count, &groups)
        return filled > 0 ? Array(groups.prefix(Int(filled))) : []
    }
}
