@testable import LodestarCore
import XCTest

final class MeetingsTests: XCTestCase {
    func testSniffsZoomFromLocation() {
        let link = Meetings.sniff(url: nil,
                                  location: "Join: https://acme.zoom.us/j/91234567890?pwd=abC123",
                                  notes: nil)
        XCTAssertEqual(link, Meetings.Link(provider: .zoom,
                                           url: "https://acme.zoom.us/j/91234567890?pwd=abC123"))
    }

    func testSniffsMeetFromNotes() {
        let notes = "Agenda:\n1. Roadmap\n\nJoin: https://meet.google.com/abc-defg-hij?authuser=1\n"
        let link = Meetings.sniff(url: nil, location: "Conference Room 4", notes: notes)
        XCTAssertEqual(link?.provider, .meet)
        XCTAssertEqual(link?.url, "https://meet.google.com/abc-defg-hij?authuser=1")
    }

    func testSniffsTeamsAndWebexAndFacetime() {
        XCTAssertEqual(Meetings.sniff(
            url: nil, location: nil,
            notes: "https://teams.microsoft.com/l/meetup-join/19%3ameeting_x/0?context=y",
        )?.provider,
        .teams)
        XCTAssertEqual(Meetings.sniff(
            url: "https://acme.webex.com/meet/rvaccone", location: nil, notes: nil,
        )?.provider,
        .webex)
        XCTAssertEqual(Meetings.sniff(
            url: nil, location: "https://facetime.apple.com/join#v=1&p=x", notes: nil,
        )?.provider,
        .facetime)
    }

    func testFieldOrderIsURLThenLocationThenNotes() {
        let link = Meetings.sniff(url: "https://meet.google.com/aaa-bbbb-ccc",
                                  location: "https://acme.zoom.us/j/1",
                                  notes: "https://acme.webex.com/meet/x")
        XCTAssertEqual(link?.provider, .meet, "the URL property is the most trusted field")
    }

    func testNonMeetingLinksAreNotMeetings() {
        XCTAssertNil(Meetings.sniff(url: "https://zoom.us/pricing", location: nil, notes: nil))
        XCTAssertNil(Meetings.sniff(url: nil, location: "Conference Room 4",
                                    notes: "See https://github.com/acme/repo"))
        XCTAssertNil(Meetings.sniff(url: nil, location: nil, notes: nil))
    }

    func testZoomTransformsToTheAppWithPassword() {
        let link = Meetings.Link(provider: .zoom,
                                 url: "https://acme.zoom.us/j/91234567890?pwd=abC123")
        let native = Meetings.nativeJoin(for: link)
        XCTAssertEqual(native, Meetings.NativeJoin(
            url: "zoommtg://acme.zoom.us/join?confno=91234567890&pwd=abC123",
            bundleIDs: ["us.zoom.xos"],
        ))
    }

    func testZoomPersonalRoomDoesNotTransform() {
        let link = Meetings.Link(provider: .zoom, url: "https://zoom.us/my/rvaccone")
        XCTAssertNil(Meetings.nativeJoin(for: link))
    }

    func testTeamsWrapsItsOwnLink() {
        let link = Meetings.Link(provider: .teams,
                                 url: "https://teams.microsoft.com/l/meetup-join/19%3ax/0")
        XCTAssertEqual(Meetings.nativeJoin(for: link)?.url,
                       "msteams://teams.microsoft.com/l/meetup-join/19%3ax/0")
    }

    func testEarliestLinkWinsWhenNotesCarryTwo() {
        let notes = "Join: https://meet.google.com/abc-defg-hij\n"
            + "(old link: https://acme.zoom.us/j/111)"
        XCTAssertEqual(Meetings.sniff(url: nil, location: nil, notes: notes)?.provider, .meet)
        let reversed = "https://acme.zoom.us/j/111 moved to https://meet.google.com/abc-defg-hij"
        XCTAssertEqual(Meetings.sniff(url: nil, location: nil, notes: reversed)?.provider, .zoom)
    }

    func testMeetLookupAndZoomGovAreMeetings() throws {
        XCTAssertEqual(Meetings.sniff(url: "https://meet.google.com/lookup/team-standup",
                                      location: nil, notes: nil)?.provider, .meet)
        let gov = Meetings.sniff(url: "https://agency.zoomgov.com/j/1600000000",
                                 location: nil, notes: nil)
        XCTAssertEqual(gov?.provider, .zoom)
        XCTAssertNil(try Meetings.nativeJoin(for: XCTUnwrap(gov)),
                     "the government client is not the consumer client")
        XCTAssertTrue(Meetings.isMeetingHost("agency.zoomgov.com"))
    }

    func testEncodedPasswordSurvivesTheTransform() {
        let link = Meetings.Link(provider: .zoom,
                                 url: "https://zoom.us/j/123?pwd=a%2Bb%3D")
        XCTAssertEqual(Meetings.nativeJoin(for: link)?.url,
                       "zoommtg://zoom.us/join?confno=123&pwd=a%2Bb%3D",
                       "queryItems decodes and re-embedding corrupts encoded bytes")
    }

    func testTeamsOffersBothClients() {
        let link = Meetings.Link(provider: .teams,
                                 url: "https://teams.microsoft.com/l/meetup-join/19%3ax/0")
        XCTAssertEqual(Meetings.nativeJoin(for: link)?.bundleIDs,
                       ["com.microsoft.teams2", "com.microsoft.teams"])
    }

    func testBrowserProvidersHaveNoNativeJoin() {
        for provider in [Meetings.Provider.meet, .webex, .facetime] {
            let link = Meetings.Link(provider: provider, url: "https://example.com/x")
            XCTAssertNil(Meetings.nativeJoin(for: link))
        }
    }

    func testCalendarNameOutranksAccountName() {
        let resolved = Meetings.mappedProfile(calendar: "Standups", account: "Work",
                                              mappings: ["standups": "personal",
                                                         "work": "google-work"])
        XCTAssertEqual(resolved?.profile, "personal")
        XCTAssertEqual(resolved?.decider, .calendar("Standups"))
    }

    func testAccountAnswersWhenCalendarIsUnmapped() {
        let resolved = Meetings.mappedProfile(calendar: "Team offsites", account: "Work",
                                              mappings: ["Work": "google-work"])
        XCTAssertEqual(resolved?.profile, "google-work")
    }

    func testUnmappedMeansInherit() {
        XCTAssertNil(Meetings.mappedProfile(calendar: "Home", account: "iCloud",
                                            mappings: ["Work": "google-work"]),
                     "nil defers to the web routing chain, never guesses")
    }

    func testMappingMatchesCaseInsensitively() {
        let resolved = Meetings.mappedProfile(calendar: "WORK", account: nil,
                                              mappings: ["work": "google-work"])
        XCTAssertEqual(resolved?.profile, "google-work")
    }

    private func occurrence(_ id: String, startsIn minutes: Double, lasts: Double = 30,
                            title: String = "Standup") -> Meetings.Occurrence
    {
        let start = Date(timeIntervalSinceReferenceDate: 1_000_000 + minutes * 60)
        return Meetings.Occurrence(
            eventID: id, title: title, start: start,
            end: start.addingTimeInterval(lasts * 60),
            link: Meetings.Link(provider: .meet, url: "https://meet.google.com/aaa-bbbb-ccc"),
            calendar: "Work", account: "Google",
        )
    }

    private var now: Date {
        Date(timeIntervalSinceReferenceDate: 1_000_000)
    }

    func testChipAppearsInsideTheLeadWindow() {
        let soon = occurrence("a", startsIn: 4)
        let later = occurrence("b", startsIn: 40)
        let candidate = Meetings.candidate(occurrences: [later, soon], now: now,
                                           leadMinutes: 5, spent: [])
        XCTAssertEqual(candidate?.occurrence, soon)
        XCTAssertEqual(candidate?.phase, .upcoming(minutes: 4))
        XCTAssertNil(Meetings.candidate(occurrences: [later], now: now,
                                        leadMinutes: 5, spent: []),
                     "forty minutes out is not a chip")
    }

    func testChipLivesTheWholeMeetingAndCountsIn() {
        let running = occurrence("a", startsIn: -10, lasts: 30)
        let candidate = Meetings.candidate(occurrences: [running], now: now,
                                           leadMinutes: 5, spent: [])
        XCTAssertEqual(candidate?.phase, .inProgress(minutes: 10))
        let over = occurrence("b", startsIn: -40, lasts: 30)
        XCTAssertNil(Meetings.candidate(occurrences: [over], now: now,
                                        leadMinutes: 5, spent: []),
                     "an ended meeting is nobody's chip")
    }

    func testOverlapShowsTheSoonestAndThenTheNext() {
        let first = occurrence("a", startsIn: 2)
        let second = occurrence("b", startsIn: 4)
        XCTAssertEqual(Meetings.candidate(occurrences: [second, first], now: now,
                                          leadMinutes: 5, spent: [])?.occurrence, first)
        XCTAssertEqual(Meetings.candidate(occurrences: [second, first], now: now,
                                          leadMinutes: 5, spent: [first.key])?.occurrence,
                       second,
                       "a spent chip yields to the next meeting, never resurrects")
    }

    func testSpentIsPerOccurrenceNotPerSeries() {
        let today = occurrence("series-1", startsIn: 0)
        let tomorrow = Meetings.Occurrence(
            eventID: "series-1", title: "Standup",
            start: today.start.addingTimeInterval(86400),
            end: today.end.addingTimeInterval(86400),
            link: today.link, calendar: "Work", account: "Google",
        )
        XCTAssertNotEqual(today.key, tomorrow.key,
                          "recurrence shares an event id; the key must not")
    }

    private func copy(on calendar: String, id: String, url: String, startsIn minutes: Double = 3) -> Meetings.Occurrence {
        let start = Date(timeIntervalSinceReferenceDate: 1_000_000 + minutes * 60)
        return Meetings.Occurrence(
            eventID: id, title: "Product sync", start: start, end: start.addingTimeInterval(1800),
            link: Meetings.Link(provider: .zoom, url: url), calendar: calendar, account: calendar,
        )
    }

    func testTheSameMeetingOnTwoCalendarsIsSpentOnce() {
        let work = copy(on: "Work", id: "google-1", url: "https://us02web.zoom.us/j/81234567890?pwd=abc")
        let subscribed = copy(on: "Shared", id: "exchange-9", url: "https://us02web.zoom.us/j/81234567890")
        XCTAssertEqual(work.key, subscribed.key, "one meeting, whichever calendar it came from")
        XCTAssertNil(Meetings.candidate(occurrences: [work, subscribed], now: now,
                                        leadMinutes: 5, spent: [work.key]),
                     "dismissing one copy does not raise the other")
    }

    func testTheHostsStartLinkIsTheSameMeeting() {
        let join = copy(on: "Work", id: "a", url: "https://zoom.us/j/81234567890")
        let start = copy(on: "Work", id: "b", url: "https://zoom.us/s/81234567890?zak=xyz")
        XCTAssertEqual(join.key, start.key)
    }

    func testDifferentMeetingsAtOneTimeStayApart() {
        let one = copy(on: "Work", id: "a", url: "https://zoom.us/j/81234567890")
        let other = copy(on: "Work", id: "a", url: "https://zoom.us/j/99999999999")
        XCTAssertNotEqual(one.key, other.key)
        let meet = occurrence("m", startsIn: 3)
        let teams = Meetings.Occurrence(
            eventID: "m", title: "Standup", start: meet.start, end: meet.end,
            link: Meetings.Link(provider: .meet, url: "https://meet.google.com/zzz-yyyy-xxx"),
            calendar: "Work", account: "Google",
        )
        XCTAssertNotEqual(meet.key, teams.key)
    }

    func testTheKeyKeepsNoLinkOrPasscode() {
        let work = copy(on: "Work", id: "google-1", url: "https://us02web.zoom.us/j/81234567890?pwd=secret")
        for part in ["zoom", "81234567890", "secret", "google-1"] {
            XCTAssertFalse(work.key.contains(part), "the stored key carries \(part)")
        }
    }

    func testAllSpentMeansNoChip() {
        let soon = occurrence("a", startsIn: 3)
        XCTAssertNil(Meetings.candidate(occurrences: [soon], now: now,
                                        leadMinutes: 5, spent: [soon.key]))
    }

    func testZeroLeadShowsAtTheDoorOnly() {
        let soon = occurrence("a", startsIn: 3)
        XCTAssertNil(Meetings.candidate(occurrences: [soon], now: now,
                                        leadMinutes: 0, spent: []),
                     "lead zero means the chip waits for the start")
        let started = occurrence("b", startsIn: -1)
        XCTAssertNotNil(Meetings.candidate(occurrences: [started], now: now,
                                           leadMinutes: 0, spent: []))
    }

    func testPruneDropsThePast() {
        let live = occurrence("a", startsIn: 3)
        let pruned = Meetings.prune(spent: [live.key, "gone@123"], keeping: [live])
        XCTAssertEqual(pruned, [live.key])
    }

    func testMinutesAreCountedDownNotRounded() {
        XCTAssertEqual(Meetings.phase(untilStart: 4 * 60), .upcoming(minutes: 4))
        XCTAssertEqual(Meetings.phase(untilStart: 3 * 60 + 59), .upcoming(minutes: 3))
        XCTAssertEqual(Meetings.phase(untilStart: 91), .upcoming(minutes: 1))
        XCTAssertEqual(Meetings.phase(untilStart: 61), .upcoming(minutes: 1))
    }

    func testUnderAMinuteTheSecondsCountDown() {
        XCTAssertEqual(Meetings.phase(untilStart: 60), .soon(seconds: 60))
        XCTAssertEqual(Meetings.phase(untilStart: 45.2), .soon(seconds: 46), "rounded up, so it never says 0")
        XCTAssertEqual(Meetings.phase(untilStart: 0.4), .soon(seconds: 1))
        XCTAssertEqual(Meetings.phase(untilStart: 1), .soon(seconds: 1))
    }

    func testAtTheDoorItSaysNowAndThenCountsIn() {
        XCTAssertEqual(Meetings.phase(untilStart: 0), .now)
        XCTAssertEqual(Meetings.phase(untilStart: -89), .now)
        XCTAssertEqual(Meetings.phase(untilStart: -90), .inProgress(minutes: 1))
        XCTAssertEqual(Meetings.phase(untilStart: -91), .inProgress(minutes: 1))
        XCTAssertEqual(Meetings.phase(untilStart: -40 * 60), .inProgress(minutes: 40))
        XCTAssertEqual(Meetings.phase(untilStart: -10 * 60 - 30), .inProgress(minutes: 10))
    }

    func testTheCandidateCarriesTheSamePhaseRule() {
        let soon = occurrence("a", startsIn: 0.5)
        let candidate = Meetings.candidate(occurrences: [soon], now: now, leadMinutes: 5, spent: [])
        XCTAssertEqual(candidate?.phase, .soon(seconds: 30))
    }

    private func sniffed(_ notes: String) -> Meetings.Link? {
        Meetings.sniff(url: nil, location: nil, notes: notes)
    }

    func testTheShortTeamsLinkIsAMeetingTheBrowserOpens() throws {
        let link = try XCTUnwrap(sniffed("Join: https://teams.microsoft.com/meet/2345678901?p=AbCdEf now"))
        XCTAssertEqual(link, Meetings.Link(provider: .teams, url: "https://teams.microsoft.com/meet/2345678901?p=AbCdEf"))
        XCTAssertNil(Meetings.nativeJoin(for: link), "the app's scheme takes only the long link")
    }

    func testAWebexInviteLinkIsAMeetingToldApartByItsNumber() throws {
        let url = "https://acme.webex.com/acme/j.php?MTID=m0123456789abcdef"
        let link = try XCTUnwrap(sniffed("Join \(url)."))
        XCTAssertEqual(link, Meetings.Link(provider: .webex, url: url))
        let one = copy(on: "Work", id: "a", url: url)
        let other = copy(on: "Work", id: "a", url: "https://acme.webex.com/acme/j.php?MTID=mffffffffffffffff")
        XCTAssertNotEqual(one.key, other.key)
    }

    func testTheFullStopEndingASentenceIsNotPartOfTheLink() {
        XCTAssertEqual(sniffed("Join at https://meet.google.com/abc-defg-hij.")?.url, "https://meet.google.com/abc-defg-hij")
        XCTAssertEqual(sniffed("Join at https://acme.webex.com/meet/ada.")?.url, "https://acme.webex.com/meet/ada")
    }
}
