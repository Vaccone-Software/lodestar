import Foundation
import LodestarRecords
import Stoic
import StoicTime

package final class RoadTracker {
    private var roads = FocusRoads()
    private let lock = NSLock()

    package init() {}

    func summoned(via route: Observations.Route, at now: Date = Moment.now.date) {
        lock.lock()
        roads.summoned(via: route, at: now)
        lock.unlock()
    }

    func placed(pulled: Bool, at now: Date = Moment.now.date) {
        lock.lock()
        roads.placed(pulled: pulled, at: now)
        lock.unlock()
    }

    func pulled(at now: Date = Moment.now.date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return roads.pulled(at: now)
    }

    func cmdTabbed(at now: Date = Moment.now.date) {
        lock.lock()
        roads.cmdTabbed(at: now)
        lock.unlock()
    }

    package func clicked(at now: Date = Moment.now.date) {
        lock.lock()
        roads.clicked(at: now)
        lock.unlock()
    }

    func road(at now: Date = Moment.now.date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return roads.road(at: now)
    }
}
