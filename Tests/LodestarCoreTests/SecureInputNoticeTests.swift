@testable import LodestarWindows
import XCTest

final class SecureInputNoticeTests: XCTestCase {
    typealias Holder = SecureInputNotice.Holder
    let brave = Holder(pid: 2154, name: "Brave Browser", bundleID: "com.brave.Browser")
    let ghostty = Holder(pid: 1377, name: "Ghostty", bundleID: "com.mitchellh.ghostty")
    let mail = Holder(pid: 4410, name: "Mail", bundleID: "com.apple.mail")
    let ownPID: Int32 = 852

    func on(_ front: Holder, locked: Bool = false) -> SecureInputNotice.Sample {
        .init(on: true, holder: front, frontPID: front.pid, screenLocked: locked)
    }

    func off(_ front: Holder) -> SecureInputNotice.Sample {
        .init(on: false, holder: nil, frontPID: front.pid, screenLocked: false)
    }

    func waits(_ notice: inout SecureInputNotice, _ sample: SecureInputNotice.Sample,
               file: StaticString = #filePath, line: UInt = #line)
    {
        for _ in 1 ..< SecureInputNotice.samplesToShow {
            XCTAssertEqual(notice.sample(sample), .none, file: file, line: line)
        }
    }

    func testTheAppThatTurnedItOnIsNamedAfterItGoesToTheBack() {
        var notice = SecureInputNotice(ownPID: ownPID)
        XCTAssertEqual(notice.sample(off(brave)), .none)
        XCTAssertEqual(notice.sample(on(brave)), .none, "Brave in front is someone typing a password")
        XCTAssertEqual(notice.enabler, brave)
        waits(&notice, on(ghostty))
        XCTAssertEqual(notice.sample(on(ghostty)), .show(brave))
        XCTAssertEqual(notice.sample(on(mail)), .none, "already on the glass, wherever the hand goes")
        XCTAssertEqual(notice.showing, brave)
    }

    func testSecureInputEndingTakesItDownAndSaysTheKeysAreBack() {
        var notice = SecureInputNotice(ownPID: ownPID)
        _ = notice.sample(off(brave))
        _ = notice.sample(on(brave))
        waits(&notice, on(ghostty))
        _ = notice.sample(on(ghostty))
        XCTAssertEqual(notice.sample(off(ghostty)), .hide(keysBack: true))
        XCTAssertNil(notice.showing)
        XCTAssertNil(notice.enabler)
        XCTAssertEqual(notice.sample(off(ghostty)), .none, "nothing standing, nothing to take down")
    }

    func testTheHolderBroughtForwardGoesQuietAndWaitsAgainWhenLeft() {
        var notice = SecureInputNotice(ownPID: ownPID)
        _ = notice.sample(off(brave))
        _ = notice.sample(on(brave))
        waits(&notice, on(ghostty))
        _ = notice.sample(on(ghostty))
        XCTAssertEqual(notice.sample(on(brave)), .hide(keysBack: false),
                       "brought forward, it goes quiet, but the keys are not back yet")
        waits(&notice, on(ghostty))
        XCTAssertEqual(notice.sample(on(ghostty)), .show(brave), "left again, it is named again")
    }

    func testAFieldThatLetsGoSoonSaysNothing() {
        var notice = SecureInputNotice(ownPID: ownPID)
        _ = notice.sample(off(brave))
        _ = notice.sample(on(brave))
        waits(&notice, on(ghostty))
        XCTAssertEqual(notice.sample(off(ghostty)), .none)
    }

    func testSecureInputAlreadyOnAtLaunchNamesNobody() {
        var notice = SecureInputNotice(ownPID: ownPID)
        for front in [ghostty, mail, ghostty, mail, ghostty] {
            XCTAssertEqual(notice.sample(on(front)), .none)
        }
        XCTAssertNil(notice.enabler)
        _ = notice.sample(off(ghostty))
        _ = notice.sample(on(brave))
        waits(&notice, on(ghostty))
        XCTAssertEqual(notice.sample(on(ghostty)), .show(brave), "once seen beginning, it is named")
    }

    func testALockedScreenIsTheLoginWindowsAndNamesNobody() {
        var notice = SecureInputNotice(ownPID: ownPID)
        _ = notice.sample(off(ghostty))
        XCTAssertEqual(notice.sample(on(ghostty, locked: true)), .none)
        XCTAssertNil(notice.enabler)
        for _ in 0 ..< SecureInputNotice.samplesToShow * 2 {
            XCTAssertEqual(notice.sample(on(mail)), .none)
        }
    }

    func testALockWhileStuckKeepsTheHolder() {
        var notice = SecureInputNotice(ownPID: ownPID)
        _ = notice.sample(off(brave))
        _ = notice.sample(on(brave))
        waits(&notice, on(ghostty))
        _ = notice.sample(on(ghostty))
        XCTAssertEqual(notice.sample(on(ghostty, locked: true)), .hide(keysBack: false))
        waits(&notice, on(ghostty))
        XCTAssertEqual(notice.sample(on(ghostty)), .show(brave))
    }

    func testAnUnknownHolderOrLodestarItselfIsNotNamed() {
        var notice = SecureInputNotice(ownPID: ownPID)
        _ = notice.sample(off(ghostty))
        let unknown = SecureInputNotice.Sample(on: true, holder: nil, frontPID: ghostty.pid, screenLocked: false)
        for _ in 0 ..< SecureInputNotice.samplesToShow * 2 {
            XCTAssertEqual(notice.sample(unknown), .none)
        }
        _ = notice.sample(off(ghostty))
        let own = Holder(pid: ownPID, name: "Lodestar", bundleID: nil)
        _ = notice.sample(on(own))
        for _ in 0 ..< SecureInputNotice.samplesToShow * 2 {
            XCTAssertEqual(notice.sample(on(ghostty)), .none)
        }
    }

    func testTheWordsNameTheAppAndTheWayOutForItsKind() {
        XCTAssertEqual(SecureInputNotice.sentence(brave), "Brave Browser is holding your keys")
        XCTAssertEqual(SecureInputNotice.keysBack, "Your keys are back")
        XCTAssertEqual(SecureInputNotice.way(brave),
                       "Lodestar hears no keys until you leave its password field or quit it")
        XCTAssertEqual(SecureInputNotice.way(ghostty),
                       "Lodestar hears no keys until you finish or cancel its password prompt",
                       "quitting a terminal takes its sessions with it")
        for line in [SecureInputNotice.sentence(brave), SecureInputNotice.way(brave), SecureInputNotice.way(ghostty),
                     SecureInputNotice.keysBack]
        {
            XCTAssertFalse(line.contains("—") || line.contains(";") || line.hasSuffix("."), line)
        }
    }
}
