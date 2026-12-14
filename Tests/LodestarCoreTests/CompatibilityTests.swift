import Foundation
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarRecords
@testable import LodestarText
import Stoic
import StoicJSON
import StoicSchema
import StoicSchemaTesting
import StoicSettings
import StoicStore
import XCTest

final class CompatibilityTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Compatibility").path

    private struct Format<Value: Sendable> {
        var name: String
        var schema: Schema<Value>
        var samples: [(name: String, value: Value)]
        var write: (Value) -> [UInt8]?
        var reader: JSONValue
        var reading: (@Sendable ([UInt8]) -> Decoded<Value>)?
        var verify: (@Sendable (CompatibilityFixture, Value) -> [String])?
        var olderReadersMayRefuse: [String: String] = [:]
        var generated = 50
        var warningsFail = false
        var tolerated: Set<String> = []
    }

    private func expect(_ format: Format<some Sendable>, file: StaticString = #filePath, line: UInt = #line) {
        if let release = ProcessInfo.processInfo.environment["STOIC_RECORD_COMPATIBILITY"], !release.isEmpty {
            record(format, release: release, file: file, line: line)
            return
        }
        var check = CompatibilityCheck(format.schema, options: .strict)
        check.reading = format.reading
        check.samples = format.samples.map { ($0.name, $0.value) }
        check.verify = format.verify
        check.generated = format.generated
        for (text, why) in format.olderReadersMayRefuse {
            guard let release = ReleaseVersion(text) else { return XCTFail("\(text) is not a release", file: file, line: line) }
            check.olderReadersMayRefuse[release] = why
        }
        let set: CompatibilitySet
        do {
            set = try loadCompatibilitySet(format: format.name, from: Self.root)
        } catch {
            return XCTFail("\(error)", file: file, line: line)
        }
        let report = check.report(set)
        let broken = (report.failures.filter { !($0.direction == .olderReader && format.tolerated.contains($0.code)) })
            + (format.warningsFail ? report.warnings.filter { $0.direction == .olderWriter } : [])
        for finding in broken {
            XCTFail("\"\(format.name)\": \(finding)", file: file, line: line)
        }
        XCTAssertGreaterThan(report.read, 0, "\"\(format.name)\": no released payload was read", file: file, line: line)
        XCTAssertGreaterThan(report.offered, 0, "\"\(format.name)\": no document of today's was offered to an older reader",
                             file: file, line: line)
    }

    private func record(_ format: Format<some Sendable>, release text: String, file: StaticString, line: UInt) {
        guard let release = ReleaseVersion(text) else {
            return XCTFail("STOIC_RECORD_COMPATIBILITY=\(text) is not a release version", file: file, line: line)
        }
        let folder = URL(fileURLWithPath: Self.root).appendingPathComponent(format.name)
            .appendingPathComponent(release.description)
        var files: [(String, [UInt8])] = []
        for sample in format.samples {
            guard let bytes = format.write(sample.value) else {
                return XCTFail("\"\(format.name)\": the writer could not write sample \"\(sample.name)\"", file: file, line: line)
            }
            files.append(("\(sample.name).json", bytes))
        }
        files.append(("_schema.json", format.reader.encoded(style: .pretty(indent: 2)) + [0x0A]))
        var written = 0
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, bytes) in files {
                let url = folder.appendingPathComponent(name)
                if let existing = try? Data(contentsOf: url) {
                    if Array(existing) != bytes {
                        XCTFail("\"\(format.name)\": release \(release) is already recorded with other bytes in \(name); "
                            + "a released promise is not rewritten", file: file, line: line)
                    }
                    continue
                }
                try Data(bytes).write(to: url)
                written += 1
            }
        } catch {
            return XCTFail("recording \"\(format.name)\" \(release) failed: \(error)", file: file, line: line)
        }
        if written > 0 {
            XCTFail("recorded \(written) file(s) for \"\(format.name)\" \(release): commit \(folder.path)", file: file, line: line)
        }
    }

    private static let notes: [(name: String, value: FeedbackEntry)] = [
        ("typical", FeedbackEntry(Feedback(message: "The strip is quicker than I expected.", replyTo: "reader@example.com",
                                           version: Lodestar.version, macos: "27.0.0"))),
        ("with-report", FeedbackEntry(Feedback(message: "Dictation stopped after a minute.", replyTo: "",
                                               version: Lodestar.version, macos: "27.0.0",
                                               diagnostics: "12:00:01.000 INFO boot\n12:00:02.500 ERR  speech: the recognizer stopped\n"))),
        ("no-reply", FeedbackEntry(Feedback(message: "One line, no address.", version: Lodestar.version, macos: "27.0.1"))),
        ("unicode", FeedbackEntry(Feedback(message: "Café ☕ and “quotes”,\nthen a second line with a tab\there.",
                                           replyTo: "réponse@example.com", version: Lodestar.version, macos: "27.0.0"))),
    ]

    private static let entryReader: JSONValue = parse("""
    {"$schema": "http://json-schema.org/draft-07/schema#", "type": "object", "required": ["feedback", "schema"],
     "properties": {"schema": {"type": "integer", "minimum": 1},
      "feedback": {"type": "object", "required": ["macos", "message", "replyTo", "version"],
       "properties": {"diagnostics": {"type": "string"}, "macos": {"type": "string"}, "message": {"type": "string"},
                      "replyTo": {"type": "string"}, "version": {"type": "string"}}}}}
    """)

    func testTheFeedbackEntryStillReadsWhatEveryReleaseWrote() {
        expect(Format(
            name: "feedback-entry",
            schema: .codable(FeedbackEntry.self, examples: Self.notes.map(\.value)),
            samples: Self.notes,
            write: { try? FeedbackEntry.codec.encode($0) },
            reader: Self.entryReader,
            reading: nil,
            verify: { fixture, _ in
                do {
                    let entry = try FeedbackEntry.codec.decode(fixture.bytes)
                    return entry.schema >= FeedbackEntry.schema ? [] : ["the codec read schema \(entry.schema)"]
                } catch {
                    return ["the outbox's codec cannot read it, so the outbox would discard this note: \(error)"]
                }
            },
        ))
    }

    func testTheReleaseBeforeReadsTheNotesThisBuildQueues() throws {
        for (name, entry) in Self.notes {
            let written = try FeedbackEntry.codec.encode(entry)
            let read = try Released_0_54_22.FeedbackEntry.decode(written)
            XCTAssertEqual(read.schema, entry.schema, name)
            XCTAssertEqual(read.feedback.message, entry.feedback.message, name)
            XCTAssertEqual(read.feedback.replyTo, entry.feedback.replyTo, name)
            XCTAssertEqual(read.feedback.version, entry.feedback.version, name)
            XCTAssertEqual(read.feedback.macos, entry.feedback.macos, name)
            XCTAssertEqual(read.feedback.diagnostics, entry.feedback.diagnostics, name)
        }
    }

    func testALaterEntryFormatIsReadAndAnEarlierOneIsNot() throws {
        let later = Array(#"{"feedback":{"macos":"27.0.0","message":"hi","newer":[1,2],"replyTo":"","version":"9.9.9"},"future":true,"schema":2}"#.utf8)
        let read = try FeedbackEntry.codec.decode(later)
        XCTAssertEqual(read.schema, 2)
        XCTAssertEqual(read.feedback.message, "hi")
        let earlier = Array(#"{"feedback":{"macos":"27.0.0","message":"hi","replyTo":"","version":"0.1.0"},"schema":0}"#.utf8)
        XCTAssertThrowsError(try FeedbackEntry.codec.decode(earlier))
    }

    func testTodaysWriterWritesTheBytesReleasesWroteForTheSameNote() throws {
        let folder = URL(fileURLWithPath: Self.root).appendingPathComponent("feedback-entry/0.50.0")
        for name in ["typical", "with-report", "no-reply", "unicode"] {
            let bytes = try Array(Data(contentsOf: folder.appendingPathComponent("\(name).json")))
            let entry = try FeedbackEntry.codec.decode(bytes)
            XCTAssertEqual(try FeedbackEntry.codec.encode(entry), bytes,
                           "release 0.50.0's sample \"\(name)\" is not what this build writes for the same note")
        }
    }

    private static let configSamples: [(name: String, value: ConfigFile)] = {
        var tuned = ConfigFile()
        tuned.lode.tap = false
        tuned.lode.trigger = .leftCommand
        tuned.app.channel = .preview
        tuned.app.autoUpdate = false
        tuned.app.units = "metric"
        tuned.gestures["scroll"] = false
        tuned.web.default = "brave:Work"
        tuned.web.routes = ["example.com": "brave:Work"]
        tuned.web.links = ["docs": ConfigFile.Web.Link(profile: nil, url: "example.com/docs")]
        tuned.scroll.speed = 2200
        tuned.clipboard.maxSizeMB = 200
        tuned.draft.editingStyle = .vim
        tuned.draft.words = ["Lodestar": true]
        tuned.mice.reversedWheels = ["1133:49271": "Desk Mouse"]
        tuned.keys = ["10": "§"]
        return [("defaults", ConfigFile()), ("tuned", tuned)]
    }()

    private static func configBytes(_ value: ConfigFile) -> [UInt8]? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("compat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("lodestar.json")
            try ConfigStore.materialize(at: url)
            if value != ConfigFile() {
                _ = try ConfigStore.store(at: url).blockingUpdate { $0 = value }
            }
            return try Array(Data(contentsOf: url))
        } catch {
            return nil
        }
    }

    func testTheConfigStillReadsWhatEveryReleaseWrote() {
        expect(Format(
            name: "config",
            schema: ConfigFile.schema,
            samples: Self.configSamples,
            write: Self.configBytes,
            reader: ConfigFile.jsonSchema(),
            reading: { bytes in
                ConfigStore.Store.read(bytes, schema: ConfigFile.schema, format: .handEdited, options: ConfigStore.options())
            },
            verify: { fixture, file in
                var problems: [String] = []
                if fixture.name == "defaults", file != ConfigFile() {
                    problems.append("a file with only its header reads as something other than the defaults")
                }
                if fixture.name == "tuned", file.scroll.speed != 2200 {
                    problems.append("scroll.speed, written as 2200, reads as \(file.scroll.speed)")
                }
                return problems
            },
            olderReadersMayRefuse: [:],
            generated: 0,
            warningsFail: true,
            tolerated: ["additionalProperties"],
        ))
    }

    func testOlderSpellingsStillMeanWhatTheyMeant() throws {
        func read(_ release: String, _ name: String) throws -> ConfigFile {
            let url = URL(fileURLWithPath: Self.root).appendingPathComponent("config/\(release)/\(name).json")
            let decoded = try ConfigStore.Store.read(Array(Data(contentsOf: url)), schema: ConfigFile.schema,
                                                     format: .handEdited, options: ConfigStore.options())
            return try XCTUnwrap(decoded.value, "release \(release)'s \(name): \(decoded.errors)")
        }
        XCTAssertEqual(try read("0.9.10", "hyper-spelling").lode.trigger, .rightCommand, "hyper's raw-hyper folds into the default")
        XCTAssertEqual(try read("0.9.10", "hyper-spelling").scroll.speed, 2000)
        let old = try read("0.21.0", "registry-and-old-gestures")
        XCTAssertFalse(old.gestures["launcher"], "gestures.searcher is the launcher's switch")
        XCTAssertEqual(old.web.default, "brave:Work", "a profile named through the retired registry reads as its reference, then as the default")
        XCTAssertEqual(old.web.routes["example.com"], "brave:Work")
        XCTAssertEqual(old.web.links["tracker"]?.profile, "brave:Work")
        let switches = try read("0.40.0", "old-switches")
        XCTAssertFalse(switches.gestures["commands"], "gestures.menu-search is the commands bar's switch")
        XCTAssertFalse(switches.observations.logbook, "observations.enabled is the logbook's switch")
    }

    private static let stateSamples: [(name: String, value: PersistedState)] = {
        let session = "1730000000.0"
        var state = PersistedState()
        state.version = Lodestar.stateVersion
        state.breaths = [BreathRecord(path: "gb", orientation: "horizontal", members: [
            BreathMember(windowID: 4101, bundleID: "com.example.One", appName: "One", title: "one",
                         frame: CGRect(x: 0, y: 25, width: 960, height: 1055), display: "DISPLAY-A"),
            BreathMember(windowID: 4102, bundleID: nil, appName: "Two", title: "two",
                         frame: CGRect(x: 960, y: 25, width: 960, height: 1055)),
        ], orientations: ["DISPLAY-A": "horizontal"])]
        state.latestBreath = "gb"
        state.parked = [7001: CGRect(x: 1900, y: 1060, width: 1920, height: 1080)]
        state.parkedSession = session
        state.usage = ["One": UsageRecord(count: 42, last: Date(timeIntervalSinceReferenceDate: 783_000_000.5))]
        state.walkStep = 3
        state.walkCompletedVersion = Lodestar.version
        state.walkDoor = "speak"
        state.editorConsentAt = Date(timeIntervalSinceReferenceDate: 783_100_000.25)
        state.draftModelsConsentAt = Date(timeIntervalSinceReferenceDate: 783_200_000.25)
        state.meetingSpent = ["standup@2026-04-01T09:00"]
        state.coachStandingSince = ["breath:gb": Date(timeIntervalSinceReferenceDate: 783_100_000.25)]
        state.curriculum = ["breaths": Curriculum.Record(offers: 2, lastOfferedAt: Date(timeIntervalSinceReferenceDate: 783_100_000.25),
                                                         completedAt: nil)]
        state.editingStyleSettled = true
        state.dailyCount = DailyCount.Record(installedAt: Date(timeIntervalSinceReferenceDate: 782_000_000.5),
                                             lastSentDay: "2026-11-11",
                                             pending: .init(day: "2026-11-12",
                                                            due: Date(timeIntervalSinceReferenceDate: 784_700_000.25)))
        return [("typical", state), ("empty", PersistedState())]
    }()

    private static let stateReader: JSONValue = parse("""
    {"$schema": "http://json-schema.org/draft-07/schema#", "type": "object", "required": ["breaths", "parked"],
     "properties": {"version": {"type": "integer"}, "breaths": {"type": "array"}, "latestBreath": {"type": "string"},
      "parked": {"type": "array"}, "parkedSession": {"type": "string"}, "usage": {"type": "object"},
      "walkStep": {"type": "integer"}, "walkCompletedVersion": {"type": "string"}, "walkDoor": {"type": "string"},
      "editorConsentAt": {"type": "number"}, "draftModelsConsentAt": {"type": "number"}, "meetingSpent": {"type": "array", "items": {"type": "string"}},
      "coachStandingSince": {"type": "object"}, "curriculum": {"type": "object"}, "editingStyleSettled": {"type": "boolean"}}}
    """)

    func testTheStateStillReadsWhatEveryReleaseWrote() {
        expect(Format(
            name: "state",
            schema: .codable(PersistedState.self, examples: Self.stateSamples.map(\.value)),
            samples: Self.stateSamples,
            write: { StateFiles.encode($0) },
            reader: Self.stateReader,
            reading: nil,
            verify: { fixture, state in
                guard StateFiles.decode(fixture.bytes) != nil else { return ["StateFiles.decode cannot read it"] }
                guard state.breaths.allSatisfy({ !$0.members.isEmpty }) else { return ["a breath lost its members"] }
                return []
            },
        ))
    }

    func testTheReleaseBeforeReadsTheStateThisBuildWrites() throws {
        for (name, state) in Self.stateSamples {
            let written = try XCTUnwrap(StateFiles.encode(state), name)
            let read = try XCTUnwrap(Released_0_54_22.PersistedState.decode(written), "\(name): 0.54.22 cannot read it")
            XCTAssertEqual(read.breaths.count, state.breaths.count, name)
            XCTAssertEqual(read.latestBreath, state.latestBreath, name)
            XCTAssertEqual(read.parked.count, state.parked.count, name)
            XCTAssertEqual(read.walkDoor, state.walkDoor, name)
            XCTAssertEqual(read.editingStyleSettled, state.editingStyleSettled, name)
            XCTAssertEqual(read.coachStandingSince, state.coachStandingSince, name)
        }
    }

    func testTheStateRewritesAsTheReleaseWroteIt() throws {
        for (release, name) in [("0.54.5", "typical"), ("0.54.11", "typical"), ("0.54.11", "empty")] {
            let url = URL(fileURLWithPath: Self.root).appendingPathComponent("state/\(release)/\(name).json")
            let bytes = try Array(Data(contentsOf: url))
            let state = try XCTUnwrap(StateFiles.decode(bytes), "release \(release)'s \(name)")
            XCTAssertEqual(StateFiles.encode(state), bytes, "release \(release)'s \(name) is not what this build writes back")
        }
    }

    func testAStateWithNoVersionIsLiftedAndRead() throws {
        let bytes = Array(#"{"breaths":[],"parked":[]}"#.utf8)
        let lifted = StateMigrations.lift(Data(bytes))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: lifted) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, Lodestar.stateVersion)
        XCTAssertNotNil(StateFiles.decode(bytes))
    }

    private typealias Release = ReleaseOnThisMac

    private enum ReleaseDocument: Sendable, Codable, Hashable {
        case record(Release.Record)
        case entry(Release.Entry)
        case delivery(LifecycleDelivery<Release, String>)

        private struct Name: CodingKey {
            let stringValue: String
            var intValue: Int? {
                nil
            }

            init?(stringValue: String) {
                self.stringValue = stringValue
            }

            init?(intValue _: Int) {
                nil
            }
        }

        init(from decoder: any Decoder) throws {
            let keys = try decoder.container(keyedBy: Name.self)
            if keys.contains(Name(stringValue: "lifecycle")!) {
                self = try .record(Release.Record(from: decoder))
            } else if keys.contains(Name(stringValue: "effect")!) {
                self = try .delivery(LifecycleDelivery<Release, String>(from: decoder))
            } else {
                self = try .entry(Release.Entry(from: decoder))
            }
        }

        func encode(to encoder: any Encoder) throws {
            switch self {
            case let .record(value): try value.encode(to: encoder)
            case let .entry(value): try value.encode(to: encoder)
            case let .delivery(value): try value.encode(to: encoder)
            }
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            CompatibilityTests.releaseBytes(lhs) == CompatibilityTests.releaseBytes(rhs)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(CompatibilityTests.releaseBytes(self))
        }
    }

    private static func releaseBytes(_ document: ReleaseDocument) -> [UInt8]? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? Array(encoder.encode(document))
    }

    private static func fixedKey(_ record: Release.Record) throws -> Release.Record {
        let encoder = JSONEncoder()
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoder.encode(record)) as? [String: Any])
        object["key"] = "0123456789abcdef0123456789abcdef"
        return try JSONDecoder().decode(Release.Record.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private static let releaseSamples: [(name: String, value: ReleaseDocument)] = {
        do {
            let start = Moment(sinceEpoch: .seconds(1_767_225_600))
            func at(_ minutes: Int) -> Moment {
                start + .seconds(minutes * 60)
            }
            var samples: [(String, ReleaseDocument)] = []
            func step(_ record: Release.Record, _ event: Release.Event, by: Release.Principal, because: String,
                      at moment: Moment, _ name: String) throws -> Release.Record
            {
                let change = try record.applying(event, by: by, because: because, at: moment)
                samples.append(("record-\(name)", .record(change.record)))
                for entry in change.entries {
                    samples.append(("entry-\(name)", .entry(entry)))
                }
                return change.record
            }
            let offered = try fixedKey(.new(in: .offered, by: .updater, because: "the stable feed offered it", at: start))
            samples.append(("record-offered", .record(offered)))
            var record = try step(offered, .download, by: .updater, because: "the download began", at: at(1), "downloading")
            record = try step(record, .verified, by: .updater, because: "its signature, identity and version 0.54.25 checked out",
                              at: at(3), "staged")
            record = try step(record, .apply, by: .updater, because: "swapped in over 0.54.24 by pid 4242; its watchdog follows",
                              at: at(40), "applying")
            let running = try step(record, .confirm, by: .successor(pid: 4243),
                                   because: "this build, 0.54.25, is the one the update applied", at: at(41), "running")
            let rolledBack = try step(running, .rollBack, by: .watchdog,
                                      because: "0.54.25 never took the pid file, and 0.54.24 was put back", at: at(42), "rolled-back")
            _ = try step(record, .unchanged, by: .successor(pid: 4243),
                         because: "relaunched as 0.54.24, which is not the 0.54.25 it applied", at: at(41), "refused")
            let imported = try fixedKey(.new(in: .refused, by: .importer,
                                             because: "the refusal tombstone an earlier build left names it", at: at(5)))
            samples.append(("record-imported", .record(imported)))
            let applied = try fixedKey(.new(in: .applying, by: .importer, because: "applied by an earlier build; from its marker", at: at(0)))
            samples.append(("record-imported-applying", .record(applied)))
            if let timed = applied.read(at: at(31)).pending.first {
                samples.append(("entry-stall", .entry(timed)))
            }
            let rolling = try running.applying(.rollBack, by: .watchdog, because: "a test", at: at(42))
            let confirming = try record.applying(.confirm, by: .successor(pid: 1), because: "a test", at: at(41))
            for (name, change) in [("running", confirming), ("rolled-back", rolling)] {
                let effect = try XCTUnwrap(change.effects.first)
                var delivery: [String: Any] = ["id": "0.54.25", "key": effect.key.rawValue]
                delivery["effect"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(effect.effect))
                let decoded = try JSONDecoder().decode(LifecycleDelivery<Release, String>.self,
                                                       from: JSONSerialization.data(withJSONObject: delivery))
                samples.append(("announce-\(name)", .delivery(decoded)))
            }
            _ = rolledBack
            return samples
        } catch {
            preconditionFailure("the release record's samples could not be made: \(error)")
        }
    }()

    private static let releaseReader: JSONValue = {
        let states = Release.State.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
        let events = Release.Event.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
        return parse("""
        {"$schema": "http://json-schema.org/draft-07/schema#", "anyOf": [
          {"type": "object", "required": ["lifecycle", "version", "key", "revision", "sequence", "created", "state", "since", "updated"],
           "properties": {"lifecycle": {"enum": ["lodestar.release"]}, "version": {"type": "integer", "minimum": 1},
                          "key": {"type": "string"}, "revision": {"type": "integer", "minimum": 1},
                          "sequence": {"type": "integer", "minimum": 0},
                          "created": {"type": "object", "required": ["at", "by", "because"]},
                          "state": {"enum": [\(states)]}, "since": {"type": "string"}, "updated": {"type": "string"},
                          "dueAt": {"type": "string"}}},
          {"type": "object", "required": ["record", "sequence", "from", "event", "to", "entered", "at", "by", "because", "effects"],
           "properties": {"record": {"type": "string"}, "sequence": {"type": "integer", "minimum": 0},
                          "from": {"enum": [\(states)]}, "to": {"enum": [\(states)]}, "event": {"enum": [\(events)]},
                          "entered": {"type": "boolean"}, "at": {"type": "string"}, "because": {"type": "string"},
                          "effects": {"type": "array", "items": {"type": "string"}}}},
          {"type": "object", "required": ["id", "key", "effect"],
           "properties": {"id": {"type": "string"}, "key": {"type": "string"}, "effect": {"type": "object"}}}]}
        """)
    }()

    func testTheReleaseRecordStillReadsWhatEveryReleaseWrote() throws {
        let recording = !(ProcessInfo.processInfo.environment["STOIC_RECORD_COMPATIBILITY"] ?? "").isEmpty
        let recorded = FileManager.default.fileExists(atPath: Self.root + "/release-record")
        guard recording || recorded else {
            for (name, document) in Self.releaseSamples {
                let bytes = try XCTUnwrap(Self.releaseBytes(document), name)
                XCTAssertEqual(try JSONDecoder().decode(ReleaseDocument.self, from: Data(bytes)), document, name)
            }
            return
        }
        expect(Format(
            name: "release-record",
            schema: .codable(ReleaseDocument.self, examples: Self.releaseSamples.map(\.value)),
            samples: Self.releaseSamples,
            write: Self.releaseBytes,
            reader: Self.releaseReader,
            reading: nil,
            verify: { _, document in
                switch document {
                case let .record(record):
                    Release.State.allCases.contains(record.written.state) ? [] : ["a state this build does not know"]
                case let .entry(entry):
                    entry.sequence >= 0 && !entry.because.isEmpty || entry.by == .timeout ? [] : ["an entry with no reason"]
                case let .delivery(delivery):
                    delivery.id.isEmpty ? ["an announcement for no release"] : []
                }
            },
            generated: 0,
        ))
    }

    func testTheNamesTheReleaseRecordWritesAreFrozen() throws {
        XCTAssertEqual(Release.name, "lodestar.release")
        XCTAssertEqual(Release.version, 1)
        XCTAssertEqual(Release.State.allCases.map(\.rawValue),
                       ["offered", "downloading", "staged", "applying", "running", "rolledBack", "refused"])
        XCTAssertEqual(Release.Event.allCases.map(\.rawValue),
                       ["download", "verified", "failed", "incompatible", "apply", "confirm", "rollBack", "unchanged", "stall", "abandon"])
        XCTAssertEqual(Release.Announcement.allCases.map(\.rawValue), ["running", "rolledBack"])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func json(_ value: some Encodable) throws -> String {
            try String(decoding: encoder.encode(value), as: UTF8.self)
        }
        XCTAssertEqual(try json(Release.Effect.announce(.running)), #"{"announce":{"_0":"running"}}"#)
        XCTAssertEqual(try json(Release.Principal.successor(pid: 7)), #"{"successor":{"pid":7}}"#)
        XCTAssertEqual(try json(Release.Principal.watchdog), #"{"watchdog":{}}"#)
    }

    private static func parse(_ text: String) -> JSONValue {
        do {
            return try JSONParser().parseValue(Array(text.utf8))
        } catch {
            preconditionFailure("the reader in this file is not JSON: \(error)")
        }
    }
}
