import ApplicationServices
@testable import LodestarWindows
import Synchronization
import XCTest

private final class Answer: Sendable {
    let value = Mutex(AXError.cannotComplete)
}

final class HungAppsTests: XCTestCase {
    private let pid: pid_t = 424_242

    private func hung(answer: Answer? = nil, alive: Bool = true, onMain: Bool = true) -> HungApps {
        HungApps(ask: { _ in answer?.value.withLock { $0 } ?? .cannotComplete },
                 alive: { _ in alive },
                 isMain: { onMain },
                 probeInterval: .milliseconds(5))
    }

    private func waitUntilAnswering(_ apps: HungApps, _ pid: pid_t) {
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !apps.isHung(pid) }, object: nil)
        wait(for: [cleared], timeout: 5)
    }

    func testATimeoutMarksTheAppAndMainSkipsOnlyThatApp() {
        let apps = hung()
        apps.heard(.cannotComplete, pid: pid)
        XCTAssertTrue(apps.isHung(pid))
        XCTAssertTrue(apps.skips(AXUIElementCreateApplication(pid)))
        XCTAssertFalse(apps.skips(AXUIElementCreateApplication(pid + 1)))
        apps.heard(.success, pid: pid)
    }

    func testOffTheMainThreadNothingIsSkipped() {
        let apps = hung(onMain: false)
        apps.heard(.cannotComplete, pid: pid)
        XCTAssertTrue(apps.isHung(pid))
        XCTAssertFalse(apps.skips(AXUIElementCreateApplication(pid)))
        apps.heard(.success, pid: pid)
    }

    func testTheProbeClearsTheMarkOnceTheAppAnswers() {
        let answer = Answer()
        let apps = hung(answer: answer)
        apps.heard(.cannotComplete, pid: pid)
        XCTAssertTrue(apps.isHung(pid))
        answer.value.withLock { $0 = .success }
        waitUntilAnswering(apps, pid)
        XCTAssertFalse(apps.skips(AXUIElementCreateApplication(pid)))
    }

    func testAnAnswerHeardElsewhereStopsTheProbe() {
        let asks = Mutex(0)
        let apps = HungApps(ask: { _ in asks.withLock { $0 += 1 }; return .cannotComplete },
                            alive: { _ in true }, isMain: { true }, probeInterval: .milliseconds(5))
        apps.heard(.cannotComplete, pid: pid)
        let probing = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in asks.withLock { $0 } >= 2 }, object: nil)
        wait(for: [probing], timeout: 5)
        apps.heard(.success, pid: pid)
        let settled = asks.withLock { $0 }
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertLessThanOrEqual(asks.withLock { $0 }, settled + 1)
    }

    func testAnAppThatQuitIsForgotten() {
        let apps = hung(alive: false)
        apps.heard(.cannotComplete, pid: pid)
        waitUntilAnswering(apps, pid)
    }

    func testAnyAnswerClearsButAnUnrelatedErrorDoesNot() {
        let apps = hung()
        apps.heard(.cannotComplete, pid: pid)
        apps.heard(.apiDisabled, pid: pid)
        apps.heard(.failure, pid: pid)
        XCTAssertTrue(apps.isHung(pid))
        apps.heard(.noValue, pid: pid)
        XCTAssertFalse(apps.isHung(pid))
    }

    func testTheAnswerIsHeardThroughTheElement() {
        let apps = hung()
        let element = AXUIElementCreateApplication(pid)
        apps.heard(.cannotComplete, from: element)
        XCTAssertTrue(apps.isHung(pid))
        apps.heard(.success, from: element)
        XCTAssertFalse(apps.isHung(pid))
    }
}
