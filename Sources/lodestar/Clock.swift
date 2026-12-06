import Foundation
import LodestarCore
import Stoic
import StoicTime

struct Clock {
    let now: () -> Date
    let after: (TimeInterval, DispatchWorkItem) -> Void

    static let live = Clock(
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
