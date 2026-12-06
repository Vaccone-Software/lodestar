import Foundation
import LodestarCore
import Stoic
import StoicStore

enum LaunchEntry {
    static func begin(_ guardian: LaunchGuard, watchdog: MainThreadWatchdog) -> RunMarker.Mode {
        let mode = RunMarker.Mode(guardian.beginLaunch())
        if case .safe = mode {
            watchdog.response = .logOnly
        }
        return mode
    }
}
