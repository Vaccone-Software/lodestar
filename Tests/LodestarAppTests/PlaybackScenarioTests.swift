@testable import lodestar
@testable import LodestarDraft
import XCTest

final class PlaybackScenarioTests: XCTestCase {
    func testMusicPausesForTheDraftAndResumesAtItsEnd() {
        let stage = Stage()
        stage.sharedRoute = true
        stage.playing = ["com.apple.Music"]
        stage.lode(".")
        XCTAssertEqual(stage.pausedPlayers, ["com.apple.Music"], "paused as listening starts")
        _ = stage.press("return")
        XCTAssertEqual(stage.playedPlayers, ["com.apple.Music"], "the profile is musical, so resume at once")
    }

    func testResumeWaitsForTheMusicProfile() {
        let stage = Stage()
        stage.sharedRoute = true
        stage.playing = ["com.apple.Music"]
        stage.lode(".")
        stage.setOutputRate(16000)
        _ = stage.press("return")
        XCTAssertTrue(stage.playedPlayers.isEmpty, "resuming into the telephone band helps no one")
        stage.setOutputRate(44100)
        XCTAssertEqual(stage.playedPlayers, ["com.apple.Music"], "the profile returned, and so did the music")
        stage.clock.advance(by: 5)
        XCTAssertEqual(stage.playedPlayers.count, 1, "the backstop was cancelled by the real resume")
    }

    func testResumeBackstopFiresWhenTheProfileNeverReturns() {
        let stage = Stage()
        stage.sharedRoute = true
        stage.playing = ["com.apple.Music"]
        stage.lode(".")
        stage.setOutputRate(16000)
        _ = stage.press("return")
        stage.clock.advance(by: 3)
        XCTAssertEqual(stage.playedPlayers, ["com.apple.Music"], "three seconds is as long as the music waits")
    }

    func testNoPauseWithoutASharedBluetoothRoute() {
        let stage = Stage()
        stage.sharedRoute = false
        stage.playing = ["com.apple.Music"]
        stage.lode(".")
        stage.clock.advance(by: 5)
        XCTAssertTrue(stage.pausedPlayers.isEmpty)
    }

    func testNothingPlayingMeansNothingHappens() {
        let stage = Stage()
        stage.sharedRoute = true
        stage.lode(".")
        _ = stage.press("return")
        stage.clock.advance(by: 5)
        XCTAssertTrue(stage.pausedPlayers.isEmpty)
        XCTAssertTrue(stage.playedPlayers.isEmpty)
    }

    func testAHandRestartOwesNoResume() {
        let stage = Stage()
        stage.sharedRoute = true
        stage.playing = ["com.apple.Music"]
        stage.lode(".")
        stage.setOutputRate(16000)
        _ = stage.press("return")
        stage.playing = ["com.apple.Music"]
        stage.setOutputRate(44100)
        XCTAssertTrue(stage.playedPlayers.isEmpty, "audible again means resumed by hand, not by us")
        stage.clock.advance(by: 5)
        XCTAssertTrue(stage.playedPlayers.isEmpty, "and the backstop owes nothing either")
    }

    func testEveryPlayingPlayerIsPausedAndResumed() {
        let stage = Stage()
        stage.sharedRoute = true
        stage.playing = ["com.apple.Music", "com.spotify.client"]
        stage.lode(".")
        XCTAssertEqual(stage.pausedPlayers.sorted(), ["com.apple.Music", "com.spotify.client"])
        _ = stage.press("return")
        XCTAssertEqual(stage.playedPlayers.sorted(), ["com.apple.Music", "com.spotify.client"])
    }

    func testTheNextDraftInheritsThePause() {
        let stage = Stage()
        stage.sharedRoute = true
        stage.playing = ["com.apple.Music"]
        stage.lode(".")
        stage.setOutputRate(16000)
        _ = stage.press("return")
        XCTAssertTrue(stage.playedPlayers.isEmpty, "the resume is pending, not sent")
        stage.lode(".")
        stage.clock.advance(by: 5)
        XCTAssertTrue(stage.playedPlayers.isEmpty, "the pause stands through the second draft")
        _ = stage.press("return")
        stage.setOutputRate(44100)
        XCTAssertEqual(stage.playedPlayers, ["com.apple.Music"], "one resume, after the last draft")
    }
}

final class PlaybackHandoverTests: XCTestCase {
    func testAHeadsetThatTakesOverWhileTheRouteIsAskedIsStillAsked() {
        var asks: [(String?, (Bool) -> Void)] = []
        var paused = 0
        let world = PlaybackPause.World(
            sharedRoute: { input, done in asks.append((input, done)) },
            pausePlaying: { done in paused += 1; done(["com.apple.Music"]) },
            resumePlayers: { owed, done in done(owed) },
            audibleTabs: { done in done(0) }, pressPlayPause: {},
            outputRate: { done in done(44100) },
            watchRate: { _ in {} },
        )
        let pause = PlaybackPause(world: world, clock: VirtualClock().clock)
        pause.dictationBegan(input: "MacBook Pro Microphone")
        pause.dictationBegan(input: "Cypress")
        XCTAssertEqual(asks.map(\.0), ["MacBook Pro Microphone"])
        asks[0].1(false)
        XCTAssertEqual(asks.map(\.0), ["MacBook Pro Microphone", "Cypress"], "the headset is asked about too")
        asks[1].1(true)
        XCTAssertEqual(paused, 1, "and the music steps aside")
    }

    func testTheSameInputTwiceIsAskedOnce() {
        var asks: [String?] = []
        let world = PlaybackPause.World(
            sharedRoute: { input, done in asks.append(input); DispatchQueue.main.async { done(false) } },
            pausePlaying: { done in done([]) }, resumePlayers: { owed, done in done(owed) },
            audibleTabs: { done in done(0) }, pressPlayPause: {},
            outputRate: { done in done(44100) }, watchRate: { _ in {} },
        )
        let pause = PlaybackPause(world: world, clock: VirtualClock().clock)
        pause.dictationBegan(input: "Cypress")
        pause.dictationBegan(input: "Cypress")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(asks, ["Cypress"])
    }

    func testARouteAnsweredAfterTheDraftClosedPausesNothing() {
        var asks: [(Bool) -> Void] = []
        var paused = 0
        var presses = 0
        let world = PlaybackPause.World(
            sharedRoute: { _, done in asks.append(done) },
            pausePlaying: { done in paused += 1; done([]) },
            resumePlayers: { owed, done in done(owed) },
            audibleTabs: { done in done(1) }, pressPlayPause: { presses += 1 },
            outputRate: { done in done(44100) }, watchRate: { _ in {} },
        )
        let pause = PlaybackPause(world: world, clock: VirtualClock().clock)
        pause.dictationBegan(input: "Cypress")
        pause.dictationEnded()
        asks[0](true)
        XCTAssertEqual(paused, 0, "no draft to pause for")
        XCTAssertEqual(presses, 0, "and no video is paused for one")
    }

    func testTabsAnsweredAfterTheDraftClosedPressNothing() {
        var tabs: [(Int) -> Void] = []
        var presses = 0
        let world = PlaybackPause.World(
            sharedRoute: { _, done in done(true) },
            pausePlaying: { done in done([]) },
            resumePlayers: { owed, done in done(owed) },
            audibleTabs: { done in tabs.append(done) }, pressPlayPause: { presses += 1 },
            outputRate: { done in done(44100) }, watchRate: { _ in {} },
        )
        let pause = PlaybackPause(world: world, clock: VirtualClock().clock)
        pause.dictationBegan(input: "Cypress")
        pause.dictationEnded()
        tabs[0](1)
        XCTAssertEqual(presses, 0, "the draft closed before the tabs answered")
    }
}

final class BrowserPauseScenarioTests: XCTestCase {
    private func makeStage(tabs: Int = 1) -> Stage {
        let stage = Stage()
        stage.sharedRoute = true
        stage.audibleTabs = tabs
        return stage
    }

    func testAVideoPausesForTheDraftAndResumesAtItsEnd() {
        let stage = makeStage()
        stage.lode(".")
        XCTAssertEqual(stage.playPausePresses, 1, "pressed as listening starts")
        stage.clock.advance(by: PlaybackPause.tabCheck)
        XCTAssertEqual(stage.playPausePresses, 1, "the label fell, so the press stands")
        _ = stage.press("return")
        XCTAssertEqual(stage.playPausePresses, 2, "and the video is given back")
        XCTAssertEqual(stage.audibleTabs, 1)
    }

    func testNoLabelMeansNoPress() {
        let stage = makeStage(tabs: 0)
        stage.lode(".")
        stage.clock.advance(by: 10)
        _ = stage.press("return")
        stage.clock.advance(by: 10)
        XCTAssertEqual(stage.playPausePresses, 0)
    }

    func testNoPressWithoutASharedBluetoothRoute() {
        let stage = makeStage()
        stage.sharedRoute = false
        stage.lode(".")
        stage.clock.advance(by: 10)
        XCTAssertEqual(stage.playPausePresses, 0)
    }

    func testAPlayerThatAnswersKeepsTheToggleOut() {
        let stage = makeStage()
        stage.playing = ["com.apple.Music"]
        stage.lode(".")
        stage.clock.advance(by: 10)
        XCTAssertEqual(stage.pausedPlayers, ["com.apple.Music"])
        XCTAssertEqual(stage.playPausePresses, 0)
    }

    func testAPressThatStartedAVideoIsUndone() {
        let stage = makeStage()
        var videoPlaying = false
        stage.onPlayPause = { videoPlaying.toggle() }
        stage.lode(".")
        XCTAssertTrue(videoPlaying, "the blind toggle started it")
        stage.clock.advance(by: PlaybackPause.tabCheck)
        XCTAssertFalse(videoPlaying, "and the check stopped it")
        XCTAssertEqual(stage.playPausePresses, 2)
        _ = stage.press("return")
        stage.clock.advance(by: 10)
        XCTAssertEqual(stage.playPausePresses, 2, "the undone press owes no resume")
    }

    func testAPressThatReachedAPlayerIsPausedExactly() {
        let stage = makeStage()
        stage.onPlayPause = { [unowned stage] in stage.playing.insert("com.apple.Music") }
        stage.lode(".")
        stage.clock.advance(by: PlaybackPause.playerCheck)
        XCTAssertEqual(stage.pausedPlayers, ["com.apple.Music"], "caught at a second, not at the label's four")
        XCTAssertTrue(stage.playing.isEmpty)
        XCTAssertEqual(stage.playPausePresses, 1, "no second toggle")
        _ = stage.press("return")
        stage.clock.advance(by: 10)
        XCTAssertEqual(stage.playPausePresses, 1, "nothing is owed")
        XCTAssertTrue(stage.playedPlayers.isEmpty, "and Music was never playing to begin with")
    }

    func testAPlayerThatTookThePressLateIsStillCaught() {
        let stage = makeStage()
        stage.lode(".")
        stage.clock.advance(by: PlaybackPause.playerCheck)
        stage.playing = ["com.apple.Music"]
        stage.audibleTabs = 0
        stage.clock.advance(by: PlaybackPause.tabCheck)
        XCTAssertEqual(stage.pausedPlayers, ["com.apple.Music"])
        _ = stage.press("return")
        stage.clock.advance(by: 10)
        XCTAssertEqual(stage.playPausePresses, 1, "nothing is owed")
    }

    func testASettledPressLeavesNoCheckForTheNext() {
        var reads = 0
        var players: [String] = []
        let clock = VirtualClock()
        let world = PlaybackPause.World(
            sharedRoute: { _, done in done(true) },
            pausePlaying: { done in
                let playing = players
                players = []
                done(playing)
            },
            resumePlayers: { owed, done in done(owed) },
            audibleTabs: { done in reads += 1; done(1) },
            pressPlayPause: { players = ["com.apple.Music"] },
            outputRate: { done in done(44100) }, watchRate: { _ in {} },
        )
        let pause = PlaybackPause(world: world, clock: clock.clock)
        pause.dictationBegan(input: "Cypress")
        XCTAssertEqual(reads, 1)
        clock.advance(by: PlaybackPause.playerCheck)
        players = []
        pause.dictationEnded()
        pause.dictationBegan(input: "Cypress")
        players = []
        XCTAssertEqual(reads, 2)
        clock.advance(by: PlaybackPause.tabCheck - PlaybackPause.playerCheck)
        XCTAssertEqual(reads, 2, "the first press's check was cancelled, not left to fire")
        clock.advance(by: PlaybackPause.playerCheck)
        XCTAssertEqual(reads, 3, "the second press is judged at its own four seconds")
    }

    func testADraftShorterThanTheCheckResumesAfterIt() {
        let stage = makeStage()
        stage.lode(".")
        _ = stage.press("return")
        XCTAssertEqual(stage.playPausePresses, 1, "the press is not believed yet")
        stage.clock.advance(by: PlaybackPause.tabCheck)
        XCTAssertEqual(stage.playPausePresses, 2, "the verdict came and the video went back")
        XCTAssertEqual(stage.audibleTabs, 1)
    }

    func testTheVideoResumeWaitsForTheMusicProfile() {
        let stage = makeStage()
        stage.lode(".")
        stage.clock.advance(by: PlaybackPause.tabCheck)
        stage.setOutputRate(16000)
        _ = stage.press("return")
        XCTAssertEqual(stage.playPausePresses, 1, "resuming into the telephone band helps no one")
        stage.setOutputRate(44100)
        XCTAssertEqual(stage.playPausePresses, 2)
    }

    func testAHandRestartOwesNoPress() {
        let stage = makeStage()
        stage.lode(".")
        stage.clock.advance(by: PlaybackPause.tabCheck)
        stage.audibleTabs = 1
        _ = stage.press("return")
        stage.clock.advance(by: 10)
        XCTAssertEqual(stage.playPausePresses, 1)
    }

    func testAnotherAudibleTabIsNoSignOfAHand() {
        let stage = makeStage(tabs: 2)
        stage.lode(".")
        stage.clock.advance(by: PlaybackPause.tabCheck)
        XCTAssertEqual(stage.audibleTabs, 1)
        _ = stage.press("return")
        XCTAssertEqual(stage.playPausePresses, 2)
        XCTAssertEqual(stage.audibleTabs, 0, "the fake toggles one tab; the real ⏯ gives back the paused one")
    }

    func testTheNextDraftInheritsTheVideoPause() {
        let stage = makeStage()
        stage.lode(".")
        stage.clock.advance(by: PlaybackPause.tabCheck)
        stage.setOutputRate(16000)
        _ = stage.press("return")
        stage.lode(".")
        stage.clock.advance(by: 10)
        XCTAssertEqual(stage.playPausePresses, 1, "the pause stands through the second draft")
        _ = stage.press("return")
        stage.setOutputRate(44100)
        XCTAssertEqual(stage.playPausePresses, 2, "one press, after the last draft")
    }

    func testARestartAfterAnUndoDoesNotPressAgain() {
        var presses = 0
        let clock = VirtualClock()
        let world = PlaybackPause.World(
            sharedRoute: { _, done in done(true) },
            pausePlaying: { done in done([]) }, resumePlayers: { owed, done in done(owed) },
            audibleTabs: { done in done(1) }, pressPlayPause: { presses += 1 },
            outputRate: { done in done(44100) }, watchRate: { _ in {} },
        )
        let pause = PlaybackPause(world: world, clock: clock.clock)
        pause.dictationBegan(input: "Cypress")
        clock.advance(by: PlaybackPause.tabCheck)
        XCTAssertEqual(presses, 2, "pressed, then undone")
        pause.dictationBegan(input: "Cypress")
        clock.advance(by: PlaybackPause.tabCheck)
        XCTAssertEqual(presses, 2, "once a draft")
        pause.dictationEnded()
        pause.dictationBegan(input: "Cypress")
        XCTAssertEqual(presses, 3, "a new draft may ask again")
    }

    func testTheLabel() {
        XCTAssertTrue(BrowserTabs.isAudible("A video - YouTube - Audio playing"))
        XCTAssertTrue(BrowserTabs.isAudible("A video - YouTube - Audio playing - Memory usage - 1.0 GB"))
        XCTAssertFalse(BrowserTabs.isAudible("A video - YouTube - Memory usage - 1.0 GB"))
        XCTAssertFalse(BrowserTabs.isAudible("Audio playing tips"))
    }
}
