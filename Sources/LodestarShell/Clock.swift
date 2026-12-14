import Foundation
import LodestarCore
import Stoic
import StoicTime

package struct Clock {
    package let now: () -> Date
    package let after: (TimeInterval, DispatchWorkItem) -> Void

    package static let live = Clock(
        now: { Moment.now.date },
        after: { delay, work in
            onMain(after: .seconds(delay)) {
                if !work.isCancelled {
                    work.perform()
                }
            }
        },
    )
}
