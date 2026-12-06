import Foundation
import LodestarCore

enum BootUpkeep {
    static let settleSeconds: TimeInterval = 60

    static func schedule(after seconds: TimeInterval = settleSeconds,
                         isResident: @escaping () -> Bool,
                         tend: @escaping () -> Void)
    {
        onMain(after: .seconds(seconds)) {
            guard isResident() else { return }
            tend()
        }
    }
}
