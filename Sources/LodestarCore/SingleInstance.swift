import Foundation
import StoicStore
import Synchronization

public final class SingleInstance: Sendable {
    public struct Files: Equatable, Sendable {
        public var lock: URL
        public var pid: URL

        public init(lock: URL, pid: URL) {
            self.lock = lock
            self.pid = pid
        }
    }

    public struct Outcome: Equatable, Sendable {
        public var holdsLock = false
        public var replaced: Int32?
        public var standing: Int32?
        public var unlockedBecause: String?

        public init(holdsLock: Bool = false, replaced: Int32? = nil, standing: Int32? = nil, unlockedBecause: String? = nil) {
            self.holdsLock = holdsLock
            self.replaced = replaced
            self.standing = standing
            self.unlockedBecause = unlockedBecause
        }
    }

    public static let wait: TimeInterval = 5

    static let recordWidth = 64
    static let slack: Int64 = 1_000_000

    public let files: Files
    let selfPid: Int32
    private let processes: any InstanceProcesses
    private let clock: InstanceClock
    private let lock: FileLock
    private let fileSystem: any FileSystem

    public init(files: Files, selfPid: Int32 = ProcessInfo.processInfo.processIdentifier,
                processes: any InstanceProcesses = SystemProcesses(), clock: InstanceClock = .system,
                fileSystem: any FileSystem = OwnerOnly.fileSystem)
    {
        self.files = files
        self.selfPid = selfPid
        self.processes = processes
        self.clock = clock
        self.fileSystem = fileSystem
        lock = FileLock(path: files.lock.path, fileSystem: fileSystem)
    }

    public var holdsLock: Bool {
        lock.isHeld
    }

    /// A FileLock releases when dropped, so every holding instance is kept for the life of the process.
    private static let holders = Mutex<[SingleInstance]>([])

    public func release() {
        Log.attempt("instance lock: could not release it") { try lock.release() }
        Self.holders.withLock { $0.removeAll { $0 === self } }
    }

    @discardableResult
    public func takeOver(wait: TimeInterval = SingleInstance.wait, poll: TimeInterval = 0.025) -> Outcome {
        var outcome = Outcome()
        guard !lock.isHeld else {
            outcome.holdsLock = true
            return outcome
        }
        Log.attempt("instance lock: could not make its folder") {
            try FileManager.default.createDirectory(
                at: files.lock.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700],
            )
        }

        let taken = acquire(wait: wait, poll: poll)
        outcome.holdsLock = taken.held
        if taken.held {
            Self.holders.withLock { $0.append(self) }
            writeRecord()
            outcome.replaced = taken.asked
            if let older = replaceCopyWithoutLock(wait: wait, poll: poll) {
                if older.gone {
                    outcome.replaced = older.pid
                } else {
                    outcome.standing = older.pid
                }
            }
        } else if let why = taken.failure {
            Log.error("instance lock unavailable (\(why)) — running without it")
            outcome.unlockedBecause = why
            if let older = replaceCopyWithoutLock(wait: wait, poll: poll) {
                if older.gone {
                    outcome.replaced = older.pid
                } else {
                    outcome.standing = older.pid
                }
            }
        } else if let holder = taken.asked {
            Log.error("previous lodestar (pid \(holder)) did not exit in \(Int(wait))s — continuing anyway")
            outcome.standing = holder
            outcome.unlockedBecause = "the holder did not exit"
        } else {
            Log.error("another lodestar holds the lock and could not be identified — continuing anyway")
            outcome.unlockedBecause = "the holder could not be identified"
        }
        Log.attempt("instance lock: could not write the pid file") {
            try "\(selfPid)".write(to: files.pid, atomically: true, encoding: .utf8)
        }
        return outcome
    }

    public func awaitStanding(_ pid: Int32, upTo wait: TimeInterval, poll: TimeInterval = 0.025) -> Outcome {
        let deadline = clock.now().addingTimeInterval(wait)
        while processes.isAlive(pid), clock.now() < deadline {
            clock.pause(poll)
        }
        guard !processes.isAlive(pid) else {
            Log.error("previous lodestar (pid \(pid)) is still running after \(Int(wait))s more")
            return Outcome(holdsLock: lock.isHeld, standing: pid, unlockedBecause: lock.isHeld ? nil : "the holder did not exit")
        }
        Log.info("previous lodestar (pid \(pid)) exited; taking over")
        var outcome = takeOver(wait: SingleInstance.wait, poll: poll)
        outcome.replaced = outcome.replaced ?? pid
        return outcome
    }

    private struct Taken {
        var held: Bool
        var asked: Int32?
        var failure: String?
    }

    private func acquire(wait: TimeInterval, poll: TimeInterval) -> Taken {
        let deadline = clock.now().addingTimeInterval(wait)
        var asked: Int32?
        while true {
            do {
                if try lock.tryAcquire() {
                    return Taken(held: true, asked: asked)
                }
            } catch {
                return Taken(held: false, asked: asked, failure: "\(error)")
            }
            if let holder = Self.holder(of: files, excluding: selfPid, processes: processes), holder != asked {
                Log.info("replacing running lodestar (pid \(holder))")
                processes.terminate(holder)
                asked = holder
            }
            if clock.now() >= deadline {
                return Taken(held: false, asked: asked)
            }
            clock.pause(poll)
        }
    }

    private func replaceCopyWithoutLock(wait: TimeInterval, poll: TimeInterval) -> (pid: Int32, gone: Bool)? {
        guard let pid = Self.copyWithoutLock(in: files, excluding: selfPid, processes: processes) else { return nil }
        Log.info("replacing running lodestar (pid \(pid)), which holds no lock")
        processes.terminate(pid)
        let deadline = clock.now().addingTimeInterval(wait)
        while processes.isAlive(pid), clock.now() < deadline {
            clock.pause(poll)
        }
        if processes.isAlive(pid) {
            Log.error("previous lodestar (pid \(pid)) did not exit in \(Int(wait))s — continuing anyway")
            return (pid, false)
        }
        Log.info("previous lodestar exited; taking over")
        return (pid, true)
    }

    /// Written in place, never replaced: a new inode under this name would be a different flock.
    private func writeRecord() {
        guard let me = processes.identity(of: selfPid) else {
            Log.error("instance lock: this process could not be identified, so a later launch cannot ask it to quit")
            return
        }
        var text = "\(selfPid) \(me.started)\n"
        text += String(repeating: " ", count: max(0, Self.recordWidth - text.utf8.count))
        do {
            let file = try fileSystem.open(files.lock.path, mode: .readWrite)
            defer { Log.attempt("instance lock: could not close the lock file after writing the holder") { try fileSystem.close(file) } }
            try fileSystem.write(file, Array(text.utf8), at: 0)
        } catch {
            Log.error("instance lock: the holder's record was not written (\(error))")
        }
    }

    static func record(in lock: URL) -> (pid: Int32, started: Int64)? {
        guard let text = try? String(contentsOf: lock, encoding: .utf8) else { return nil }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count == 2, let pid = Int32(words[0]), let started = Int64(words[1]) else { return nil }
        return (pid, started)
    }

    static func holder(of files: Files, excluding me: Int32, processes: any InstanceProcesses) -> Int32? {
        guard let record = record(in: files.lock), record.pid != me,
              processes.isAlive(record.pid), processes.identity(of: record.pid)?.started == record.started
        else { return nil }
        return record.pid
    }

    static func copyWithoutLock(in files: Files, excluding me: Int32, processes: any InstanceProcesses) -> Int32? {
        guard let text = try? String(contentsOf: files.pid, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid != me, processes.isAlive(pid),
              let theirs = processes.identity(of: pid), let mine = processes.identity(of: me),
              theirs.name == mine.name,
              let written = (try? FileManager.default.attributesOfItem(atPath: files.pid.path))?[.modificationDate] as? Date,
              theirs.started <= Int64((written.timeIntervalSince1970 * 1_000_000).rounded()) + slack
        else { return nil }
        return pid
    }

    public static func runningCopy(files: Files, selfPid: Int32 = ProcessInfo.processInfo.processIdentifier,
                                   processes: any InstanceProcesses = SystemProcesses(),
                                   fileSystem: any FileSystem = OwnerOnly.fileSystem) -> Int32?
    {
        if FileManager.default.fileExists(atPath: files.lock.path) {
            let looking = FileLock(path: files.lock.path, fileSystem: fileSystem)
            if let free = try? looking.tryAcquire() {
                if free {
                    Log.attempt("instance lock: could not release the lock taken to look") { try looking.release() }
                } else if let holder = holder(of: files, excluding: selfPid, processes: processes) {
                    return holder
                }
            }
        }
        return copyWithoutLock(in: files, excluding: selfPid, processes: processes)
    }

    @discardableResult
    public static func stopRunningCopy(files: Files, selfPid: Int32 = ProcessInfo.processInfo.processIdentifier,
                                       processes: any InstanceProcesses = SystemProcesses()) -> Bool
    {
        guard let pid = runningCopy(files: files, selfPid: selfPid, processes: processes) else { return false }
        processes.terminate(pid)
        return true
    }

    public static func awaitNoRunningCopy(files: Files, timeout: TimeInterval = 10, poll: TimeInterval = 0.05,
                                          selfPid: Int32 = ProcessInfo.processInfo.processIdentifier,
                                          processes: any InstanceProcesses = SystemProcesses(),
                                          clock: InstanceClock = .system) -> Bool
    {
        let deadline = clock.now().addingTimeInterval(timeout)
        while runningCopy(files: files, selfPid: selfPid, processes: processes) != nil, clock.now() < deadline {
            clock.pause(poll)
        }
        return runningCopy(files: files, selfPid: selfPid, processes: processes) == nil
    }
}
