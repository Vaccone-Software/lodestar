import Foundation
import LodestarCore

public enum OffTap {
    public static func run(_ work: @escaping () -> Void) {
        let onMain = MainQueueOnly(value: work)
        DispatchQueue.main.async { onMain.value() }
    }
}
