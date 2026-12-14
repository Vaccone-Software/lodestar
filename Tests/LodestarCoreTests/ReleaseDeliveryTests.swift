import Foundation
@testable import LodestarConfig
import Stoic
import StoicStore
import XCTest

final class ReleaseDeliveryTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("release-delivery-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private final class Box<T>: @unchecked Sendable {
        var value: T?
    }

    func testADeliveryFinishesWhileTheMainThreadIsBusy() {
        let path = folder.appendingPathComponent("releases").path
        let records = ReleaseRecords(path: path, lockWait: .seconds(1))
        let ready = DispatchSemaphore(value: 0)
        Task.detached {
            _ = await records.boot(.init(version: "0.54.25", pid: 1, updated: "0.54.25"))
            ready.signal()
        }
        XCTAssertEqual(ready.wait(timeout: .now() + 10), .success, "boot recorded the update")

        XCTAssertTrue(Thread.isMainThread)
        let done = DispatchSemaphore(value: 0)
        let delivered = Box<Bool>()
        let presented = Box<String>()
        Task.detached {
            delivered.value = await records.deliver(deciding: { _ in .delivered },
                                                    onMain: { presented.value = $0.id })
            done.signal()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success,
                       "the delivery did not wait for the main thread, which was busy")
        XCTAssertEqual(delivered.value, true)
        XCTAssertNil(presented.value, "the words are on their way to the main thread, not yet said")
        let landed = Date(timeIntervalSinceNow: 2)
        while presented.value == nil, Date() < landed {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(presented.value, "0.54.25")
    }

    func testTheRecordsAreKeptOutOfBackupsAsSoonAsTheyExist() throws {
        let path = folder.appendingPathComponent("releases").path
        let records = ReleaseRecords(path: path, lockWait: .seconds(1))
        let ready = DispatchSemaphore(value: 0)
        Task.detached {
            _ = await records.boot(.init(version: "0.54.25", pid: 1, updated: "0.54.25"))
            ready.signal()
        }
        XCTAssertEqual(ready.wait(timeout: .now() + 10), .success)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("releases") }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let values = try folder.appendingPathComponent(file).resourceValues(forKeys: [.isExcludedFromBackupKey])
            XCTAssertEqual(values.isExcludedFromBackup, true, "\(file) is excluded from backups")
        }
    }
}

final class ReleaseLockWaitTests: XCTestCase {
    func testAWaitForTheLockOutlastsTheRetryBudget() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("release-lock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("releases").path
        let records = ReleaseRecords(path: path, lockWait: .seconds(6))
        let opened = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let result = Result<ReleaseRecords.BootResult?>()
        Task.detached {
            let held = try await ReleaseRecords.Store.open(
                at: path, journalOptions: Journal.Options(crossProcessLock: true),
            )
            opened.signal()
            try await Task.sleep(for: .seconds(3))
            try await held.close()
        }
        XCTAssertEqual(opened.wait(timeout: .now() + 10), .success)
        Task.detached {
            result.value = await records.boot(.init(version: "0.54.24", pid: 1, rolledBack: "0.54.25"))
            finished.signal()
        }
        XCTAssertEqual(finished.wait(timeout: .now() + 15), .success)
        XCTAssertEqual(result.value??.rolledBack, .rolledBack, "the boot waited for the lock and recorded the rollback")
    }

    private final class Result<T>: @unchecked Sendable {
        var value: T?
    }
}
