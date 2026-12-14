@testable import LodestarRecords
import XCTest

final class CoachPresenceTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testHardwareInputIsHuman() {
        XCTAssertTrue(Coach.isHumanOrigin(sourceStateID: 1, postingPID: 0))
    }

    func testPlainAutomationIsNotHuman() {
        XCTAssertFalse(Coach.isHumanOrigin(sourceStateID: 590_335_821, postingPID: 40671))
    }

    func testSourcelessAutomationIsNotHuman() {
        XCTAssertFalse(Coach.isHumanOrigin(sourceStateID: 0, postingPID: 40671))
    }

    func testForgedSourceIdIsStillNotHuman() {
        XCTAssertFalse(Coach.isHumanOrigin(sourceStateID: Coach.hidSystemStateID,
                                           postingPID: 40671))
    }

    func testForgedPidIsOverwrittenSoOriginStillReads() {
        XCTAssertFalse(Coach.isHumanOrigin(sourceStateID: Coach.hidSystemStateID,
                                           postingPID: 40671))
        XCTAssertTrue(Coach.isHumanOrigin(sourceStateID: Coach.hidSystemStateID,
                                          postingPID: 0))
    }

    func testPresentWhenSomeoneJustTyped() {
        XCTAssertTrue(Coach.isPresent(humanIdle: 0.05, screenLocked: false,
                                      displayAsleep: false, onConsole: true))
    }

    func testAbsentOnceTheHumanClockPassesTheCeiling() {
        XCTAssertTrue(Coach.isPresent(humanIdle: Coach.presenceCeiling - 1,
                                      screenLocked: false, displayAsleep: false,
                                      onConsole: true))
        XCTAssertFalse(Coach.isPresent(humanIdle: Coach.presenceCeiling,
                                       screenLocked: false, displayAsleep: false,
                                       onConsole: true))
    }

    func testEachWayAScreenStopsBeingWatched() {
        XCTAssertFalse(Coach.isPresent(humanIdle: 0, screenLocked: true,
                                       displayAsleep: false, onConsole: true))
        XCTAssertFalse(Coach.isPresent(humanIdle: 0, screenLocked: false,
                                       displayAsleep: true, onConsole: true))
        XCTAssertFalse(Coach.isPresent(humanIdle: 0, screenLocked: false,
                                       displayAsleep: false, onConsole: false))
    }

    func testAgentActivityNeverRefreshesTheHumanClock() {
        var lastHumanInputAt = Date.distantPast
        for second in 0 ..< 600 {
            let now = start.addingTimeInterval(Double(second))
            if Coach.isHumanOrigin(sourceStateID: Coach.hidSystemStateID,
                                   postingPID: 40671)
            {
                lastHumanInputAt = now
            }
        }
        let now = start.addingTimeInterval(600)
        XCTAssertEqual(lastHumanInputAt, .distantPast)
        XCTAssertFalse(Coach.isPresent(humanIdle: now.timeIntervalSince(lastHumanInputAt),
                                       screenLocked: false, displayAsleep: false,
                                       onConsole: true))
    }

    func testPersonIsPresentEvenWhileAnAgentIsBusy() {
        var lastHumanInputAt = Date.distantPast
        for second in 0 ..< 600 {
            let now = start.addingTimeInterval(Double(second))
            let agent = Coach.isHumanOrigin(sourceStateID: Coach.hidSystemStateID,
                                            postingPID: 40671)
            if agent {
                lastHumanInputAt = now
            }
            if second % 10 == 0,
               Coach.isHumanOrigin(sourceStateID: 1, postingPID: 0)
            {
                lastHumanInputAt = now
            }
        }
        let now = start.addingTimeInterval(600)
        XCTAssertEqual(lastHumanInputAt, start.addingTimeInterval(590))
        XCTAssertTrue(Coach.isPresent(humanIdle: now.timeIntervalSince(lastHumanInputAt),
                                      screenLocked: false, displayAsleep: false,
                                      onConsole: true))
    }

    func testTheClockRunsOutAfterThePersonLeaves() {
        let lastHumanInputAt = start
        let stillWarm = start.addingTimeInterval(Coach.presenceCeiling - 1)
        let gone = start.addingTimeInterval(Coach.presenceCeiling + 1)
        XCTAssertTrue(Coach.isPresent(humanIdle: stillWarm.timeIntervalSince(lastHumanInputAt),
                                      screenLocked: false, displayAsleep: false,
                                      onConsole: true))
        XCTAssertFalse(Coach.isPresent(humanIdle: gone.timeIntervalSince(lastHumanInputAt),
                                       screenLocked: false, displayAsleep: false,
                                       onConsole: true))
    }

    func testAQuietMomentWithAnOfferStandingSpeaks() {
        XCTAssertEqual(Coach.hold(Coach.Moment()), .speak)
    }

    func testEveryVetoNamesItself() {
        XCTAssertEqual(Coach.hold(Coach.Moment(enabled: false)), .disabled)
        XCTAssertEqual(Coach.hold(Coach.Moment(chipVisible: true)), .chipUp)
        XCTAssertEqual(Coach.hold(Coach.Moment(offerSpent: true)), .offerSpent)
        XCTAssertEqual(Coach.hold(Coach.Moment(sinceLastShown: 1)), .tooSoon)
        XCTAssertEqual(Coach.hold(Coach.Moment(sinceAnswered: 60)), .answerQuiet)
        XCTAssertEqual(Coach.hold(Coach.Moment(sinceOffered: 60)), .offerQuiet)
        XCTAssertEqual(Coach.hold(Coach.Moment(sinceThisOffered: 60,
                                               channelOffers: 2, thisOffers: 1)),
                       .retryCooldown)
        XCTAssertEqual(Coach.hold(Coach.Moment(engineQuiet: false)), .engineBusy)
        XCTAssertEqual(Coach.hold(Coach.Moment(cameraRunning: true)), .camera)
        XCTAssertEqual(Coach.hold(Coach.Moment(present: false)), .absent)
        XCTAssertEqual(Coach.hold(Coach.Moment(inputWasHuman: false)), .notHuman)
    }

    func testVetoesTakePrecedenceInOrder() {
        XCTAssertEqual(Coach.hold(Coach.Moment(enabled: false, chipVisible: true,
                                               present: false, inputWasHuman: false)),
                       .disabled)
        XCTAssertEqual(Coach.hold(Coach.Moment(cameraRunning: true, present: false)),
                       .camera)
        XCTAssertEqual(Coach.hold(Coach.Moment(present: false, inputWasHuman: false)),
                       .absent)
    }

    func testTheReshowFloorIsInclusiveAtItsEdge() {
        XCTAssertEqual(Coach.hold(Coach.Moment(sinceLastShown: Coach.reshowSeconds - 0.1)),
                       .tooSoon)
        XCTAssertEqual(Coach.hold(Coach.Moment(sinceLastShown: Coach.reshowSeconds)),
                       .speak)
    }

    func testASpentOfferStaysQuietEvenWhenEverythingElseIsPerfect() {
        XCTAssertEqual(Coach.hold(Coach.Moment(offerSpent: true, sinceLastShown: 86400)),
                       .offerSpent)
    }

    func testTheSeenCheckpointFallsInsideTheChipsLife() {
        XCTAssertLessThan(Coach.seenSeconds, Coach.chipSeconds)
        XCTAssertGreaterThan(Coach.seenSeconds, 0)
    }

    func testTheReshowFloorOutlivesTheChip() {
        XCTAssertGreaterThanOrEqual(Coach.reshowSeconds, Coach.chipSeconds)
    }
}
