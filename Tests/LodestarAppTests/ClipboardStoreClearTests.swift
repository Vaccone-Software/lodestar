@testable import lodestar
@testable import LodestarClipboard
@testable import LodestarNavigator
@testable import LodestarRecords
import StoicApple
import StoicSealed
import XCTest

final class ClipboardStoreClearTests: XCTestCase {
    private var directory: URL!
    private var custody: InMemoryKeyCustody!
    private var vault: Vault!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-clear-\(UUID().uuidString)", isDirectory: true)
        custody = InMemoryKeyCustody()
        vault = SealedFixture.vault(directory, custody: custody)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func fill(_ store: ClipboardStore, count: Int = 40) {
        for n in 0 ..< count {
            let data = Data(repeating: UInt8(n), count: 20000)
            store.record(id: ClipboardStore.identity(for: data), kind: .text,
                         items: [.init(plain: data, natives: [("public.html", data)])],
                         imageData: nil, preview: "clip \(n)", sourceBundleID: nil, sourceAppName: nil)
        }
        store.flushIO()
    }

    func testClearingAndWaitingLeavesNothingOnDiskAndNoKeyWhenItReturns() throws {
        let store = SealedFixture.clipboardStore(directory)
        fill(store)
        _ = store.pin(store.clips[3].id)
        store.saveNow()
        store.flushIO()
        XCTAssertEqual(store.clips.count, 40)
        XCTAssertEqual(custody.names, ["lodestar.ring.clipboard"])

        XCTAssertTrue(store.clearAllAndWait())

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [], "no v2, no items, no index")
        XCTAssertEqual(custody.names, [], "the ring is destroyed")
        XCTAssertEqual(store.clips.count, 0)
        XCTAssertEqual(store.pins.count, 0, "pins go with the rest")
        let again = SealedFixture.clipboardStore(directory)
        XCTAssertEqual(again.clips.count, 0)
        fill(again, count: 2)
        XCTAssertEqual(custody.names, ["lodestar.ring.clipboard"])
        again.close()
    }

    func testACopyAfterAClearOpensANewHistoryAndIsKept() {
        let store = SealedFixture.clipboardStore(directory)
        fill(store, count: 3)
        store.clearAllAndWait()
        XCTAssertEqual(custody.names, [], "no ring until something is copied")
        fill(store, count: 1)
        store.waitUntilOpen()
        store.flushIO()
        XCTAssertEqual(store.clips.count, 1, "queued while it opened, applied after")
        store.close()
        XCTAssertEqual(SealedFixture.clipboardStore(directory).clips.count, 1)
        XCTAssertEqual(custody.names, ["lodestar.ring.clipboard"])
    }

    func testAClearedHistoryNoLongerSealsTheDraftStash() {
        let store = SealedFixture.clipboardStore(directory)
        XCTAssertTrue(store.sealing.withLock { $0 })
        store.clearAllAndWait()
        XCTAssertFalse(store.sealing.withLock { $0 }, "the key is gone until a copy opens a new history")
        var resealed = 0
        store.onSealing = { resealed += 1 }
        fill(store, count: 1)
        store.waitUntilOpen()
        XCTAssertTrue(store.sealing.withLock { $0 })
        XCTAssertEqual(resealed, 1, "the draft in progress is stashed again under the new key")
        store.close()
    }

    func testChangesWhoseWriteFailedBeforeAClearAreNeverWrittenAfterIt() {
        let disk = TestDisk(newFileMode: 0o600)
        let store = ClipboardStore(root: directory, vault: vault, fileSystem: disk)
        XCTAssertEqual(store.waitUntilOpen(), .ready)
        fill(store, count: 3)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        disk.script.failWrite = EIO
        store.saveNow()
        XCTAssertTrue(store.clearAll())
        store.flushIO()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        disk.script.failWrite = nil
        fill(store, count: 1)
        store.waitUntilOpen()
        store.flushIO()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        store.close()
        XCTAssertEqual(SealedFixture.clipboardStore(directory, vault: vault).clips.count, 1,
                       "only the copy made after the clear")
    }

    func testTheCommandLineClearWorksOnTheFilesAndTheKeyWithoutOpeningTheHistory() throws {
        let store = SealedFixture.clipboardStore(directory)
        fill(store, count: 5)
        store.close()
        XCTAssertEqual(ClipboardStore.clearOnDisk(root: directory, vault: vault), .cleared)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        XCTAssertEqual(custody.names, [])
    }

    func testNothingIsClearedWhileTheKeyCannotBeAskedFor() throws {
        let store = SealedFixture.clipboardStore(directory)
        fill(store, count: 5)
        store.close()
        let before = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let locked = LockedCustody(copying: custody)
        let lockedVault = SealedFixture.vault(directory, custody: locked)
        guard case let .refused(why) = ClipboardStore.clearOnDisk(root: directory, vault: lockedVault) else { return XCTFail() }
        XCTAssertTrue(why.contains("locked"), why)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), before)

        let paused = ClipboardStore(root: directory, vault: lockedVault)
        paused.waitUntilOpen()
        XCTAssertTrue(paused.isPaused)
        XCTAssertFalse(paused.clearAll())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), before)
    }
}
