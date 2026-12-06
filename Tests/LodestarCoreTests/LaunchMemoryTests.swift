@testable import LodestarCore
import XCTest

final class LaunchMemoryTests: XCTestCase {
    private struct Reading: Decodable {
        let mode: String
        let path: String
        let events: Int
        let baseline: Int
        let peak: Int
        let stride: Int
        let switches: Int?
        let archived: Int?
        let held: Int?

        var megabytes: Double {
            Double(peak - baseline) / 1_048_576
        }
    }

    private var probe: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("probe")
    }

    private func measure(_ arguments: [String], seconds: TimeInterval = 240) throws -> Reading {
        let tool = probe
        guard FileManager.default.isExecutableFile(atPath: tool.path) else {
            XCTFail("the probe is not built beside the tests (\(tool.path)): swift build --build-tests builds it")
            throw CocoaError(.fileNoSuchFile)
        }
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        let pid = process.processIdentifier
        var data = Data()
        let reader = DispatchQueue(label: "launch-memory-reader")
        let read = DispatchSemaphore(value: 0)
        reader.async {
            data = output.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        if finished.wait(timeout: .now() + seconds) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 10)
            try? FileManager.default.removeItem(
                at: FileManager.default.temporaryDirectory.appendingPathComponent("lodestar-memprobe-\(pid)"),
            )
            XCTFail("the probe did not finish in \(Int(seconds)) s: \(arguments)")
            throw CocoaError(.fileReadUnknown)
        }
        _ = read.wait(timeout: .now() + 10)
        XCTAssertEqual(process.terminationStatus, 0, "the probe failed: \(arguments)")
        let text = String(decoding: data, as: UTF8.self)
        let line = try XCTUnwrap(text.split(separator: "\n").last { $0.hasPrefix("RESULT ") }, "no result in: \(text)")
        return try JSONDecoder().decode(Reading.self, from: Data(line.dropFirst("RESULT ".count).utf8))
    }

    private func assertCleanStart(_ reading: Reading, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan(reading.baseline, 100 << 20,
                          "a probe that starts big cannot say what the read added", file: file, line: line)
        XCTAssertLessThanOrEqual(reading.stride, 1024, "the probe measures the event as it is", file: file, line: line)
    }

    func testTheBootSeedHoldsAShardNotTheRing() throws {
        let reading = try measure(["memory-seed", "--events", "220000"])
        assertCleanStart(reading)
        XCTAssertEqual(reading.path, "stream")
        XCTAssertGreaterThan(reading.switches ?? 0, 1000, "the seed ran: it scored the switches")
        XCTAssertLessThan(reading.megabytes, 150, "the boot seed held \(Int(reading.megabytes)) MB")
    }

    func testTheRollHoldsAMonthNotTheRing() throws {
        let reading = try measure(["memory-rollup", "--events", "200000"])
        assertCleanStart(reading)
        XCTAssertEqual(reading.path, "stream")
        XCTAssertGreaterThanOrEqual(reading.archived ?? 0, 12, "the roll ran: it archived the months")
        XCTAssertLessThan(reading.megabytes, 100, "the roll held \(Int(reading.megabytes)) MB")
    }

    func testTheCoachsRefreshHoldsTheEventsAtTheirSmallSize() throws {
        let reading = try measure(["memory-coach", "--events", "220000"])
        assertCleanStart(reading)
        XCTAssertEqual(reading.held, 220_000, "every event of the window is held, as the coach needs them")
        XCTAssertLessThan(reading.megabytes, 800, "the coach's read held \(Int(reading.megabytes)) MB")
    }

    func testTheProbeReadsTheWholeReadAsLarge() throws {
        let reading = try measure(["memory-seed", "--events", "220000", "--legacy"])
        assertCleanStart(reading)
        XCTAssertEqual(reading.path, "legacy")
        XCTAssertGreaterThan(reading.megabytes, 300, "the whole read held only \(Int(reading.megabytes)) MB")
    }
}
