import AppKit
import LodestarClipboard
import LodestarCore
import LodestarShell
import Stoic
import StoicXPC

/// NSPasteboard crashes when read off its queue, and a read can block on a lazy provider, so a service reads.
package protocol PasteboardReading: AnyObject {
    func read(sourceBundleID: String?, excludedApps: Set<String>,
              done: @escaping (PasteboardSnapshot?) -> Void)
    var busy: Bool { get }
    func stop()
}

package final class InProcessPasteboardReader: PasteboardReading {
    private let board: () -> NSPasteboard
    init(board: @escaping () -> NSPasteboard = { SystemEvents.pasteboard }) {
        self.board = board
    }

    package var busy: Bool {
        false
    }

    package func read(sourceBundleID: String?, excludedApps: Set<String>,
                      done: @escaping (PasteboardSnapshot?) -> Void)
    {
        done(PasteboardRead.snapshot(of: board(), sourceBundleID: sourceBundleID, excludedApps: excludedApps))
    }

    package func stop() {}
}

package final class XPCPasteboardReader: PasteboardReading {
    static let peer = XPCPeer(service: PasteboardRead.serviceName, build: Build.id)

    private let boardName: String
    private let peer: XPCPeer
    private let fallback: InProcessPasteboardReader
    private var nextID = 0
    private var pending: (id: Int, done: (PasteboardSnapshot?) -> Void, task: Task<Void, Never>)?
    private var failures = 0
    private(set) var fellBack = false
    static let failuresBeforeFallingBack = 3

    package init(boardName: String, peer: XPCPeer = XPCPasteboardReader.peer,
                 fallback: InProcessPasteboardReader = InProcessPasteboardReader())
    {
        self.boardName = boardName
        self.peer = peer
        self.fallback = fallback
    }

    package var busy: Bool {
        pending != nil
    }

    package func read(sourceBundleID: String?, excludedApps: Set<String>,
                      done: @escaping (PasteboardSnapshot?) -> Void)
    {
        dispatchPrecondition(condition: .onQueue(.main))
        if fellBack {
            return fallback.read(sourceBundleID: sourceBundleID, excludedApps: excludedApps, done: done)
        }
        guard pending == nil else { return done(nil) }
        let request = PasteboardReadRequest(boardName: boardName, sourceBundleID: sourceBundleID,
                                            excludedApps: excludedApps.sorted())
        nextID += 1
        let id = nextID
        let peer = peer
        let task = Task { [weak self] in
            let snapshot: PasteboardSnapshot?
            var why: String?
            do throws(OperationError<XPCCallError<Never>>) {
                snapshot = try await withUrgency(.interactive) { () async throws(OperationError<XPCCallError<Never>>) -> PasteboardSnapshot in
                    try await peer.call(PasteboardReaderAPI.read, request)
                }
            } catch {
                snapshot = nil
                why = "\(error)"
                if error.rejection?.reason == .deadlineExceeded {
                    Log.error("clipboard: the reader did not answer in time")
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if let snapshot {
                    self.finish(id, snapshot)
                } else {
                    self.failed(id, why ?? "cancelled")
                }
            }
        }
        pending = (id, done, task)
    }

    private func finish(_ id: Int, _ snapshot: PasteboardSnapshot?) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        if snapshot != nil {
            failures = 0
        }
        pending.done(snapshot)
    }

    private func failed(_ id: Int, _ why: String) {
        guard pending?.id == id else { return }
        failures += 1
        Log.info("clipboard", ["reader": "failed", "why": why, "failures": failures])
        if failures >= Self.failuresBeforeFallingBack, !fellBack {
            fellBack = true
            Log.error("clipboard: the reader failed \(failures) times running, reads stay in Lodestar for this run")
        }
        finish(id, nil)
    }

    package func stop() {
        guard let pending else { return }
        pending.task.cancel()
        finish(pending.id, nil)
    }
}
