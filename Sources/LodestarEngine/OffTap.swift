import Foundation
import LodestarCore

/// An event tap stalls every app's keyboard until it returns, and macOS disables a tap that overruns.
public enum OffTap {
    public static func run(_ work: @escaping () -> Void) {
        let onMain = MainQueueOnly(value: work)
        DispatchQueue.main.async { onMain.value() }
    }
}
