import Foundation
import LodestarCore
import StoicProcess

private func option(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

private func say(_ line: String) {
    print(line)
    fflush(stdout)
}

func runCopy(_ arguments: inout [String]) {
    Log.fileEnabled = false
    guard let pidPath = option("--pid-file", in: arguments) else {
        fputs("probe copy: --pid-file is required\n", stderr)
        exit(2)
    }
    let pidFile = URL(fileURLWithPath: pidPath)
    let lockFile = option("--lock", in: arguments).map { URL(fileURLWithPath: $0) }
    let waitSeconds = option("--wait", in: arguments).flatMap(Double.init) ?? 5
    let ignoreTerm = arguments.contains("--ignore-term")
    let quitSeconds = option("--quit-seconds", in: arguments).flatMap(Double.init) ?? 0
    let maxSeconds = option("--max-seconds", in: arguments).flatMap(Double.init) ?? 60
    let me = ProcessInfo.processInfo.processIdentifier
    after(.seconds(maxSeconds), on: .global()) { exit(3) }

    say("BOOT \(me)")
    if let lockFile {
        let outcome = SingleInstance(files: .init(lock: lockFile, pid: pidFile)).takeOver(wait: waitSeconds)
        say("TOOK holds=\(outcome.holdsLock) replaced=\(outcome.replaced.map(String.init) ?? "-") "
            + "standing=\(outcome.standing.map(String.init) ?? "-")")
    } else {
        olderBuildTakeOver(pidFile: pidFile, selfPid: me, wait: waitSeconds)
    }
    if arguments.contains("--spawn-child") {
        let command = Command("/bin/sleep", ["300"], environment: Programs.environment,
                              output: .discard, errors: .discard, lifetime: .detached)
        let child: ChildProcess
        do {
            child = try ChildProcess.start(command)
        } catch {
            fputs("probe copy: could not start the child: \(error)\n", stderr)
            exit(1)
        }
        say("CHILD \(child.pid)")
    }

    signal(SIGTERM, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    source.setEventHandler {
        say("TERMED \(me)")
        if ignoreTerm {
            return
        }
        after(.seconds(quitSeconds), on: .global()) {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8),
               Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) == me
            {
                do {
                    try FileManager.default.removeItem(at: pidFile)
                } catch {
                    fputs("probe copy: could not remove its pid file: \(error)\n", stderr)
                }
            }
            say("EXITING \(me)")
            exit(0)
        }
    }
    source.resume()
    say("READY \(me)")
    dispatchMain()
}

func runStranger(_ arguments: inout [String]) {
    Log.fileEnabled = false
    guard let logPath = option("--signal-log", in: arguments) else {
        fputs("probe stranger: --signal-log is required\n", stderr)
        exit(2)
    }
    let maxSeconds = option("--max-seconds", in: arguments).flatMap(Double.init) ?? 60
    after(.seconds(maxSeconds), on: .global()) { exit(3) }
    var sources: [DispatchSourceSignal] = []
    for (name, number) in [("TERM", SIGTERM), ("HUP", SIGHUP), ("INT", SIGINT), ("USR1", SIGUSR1), ("USR2", SIGUSR2),
                           ("QUIT", SIGQUIT), ("ALRM", SIGALRM)]
    {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler {
            if let handle = FileHandle(forWritingAtPath: logPath) ?? {
                FileManager.default.createFile(atPath: logPath, contents: nil)
                return FileHandle(forWritingAtPath: logPath)
            }() {
                handle.seekToEndOfFile()
                handle.write(Data("\(name)\n".utf8))
                do {
                    try handle.close()
                } catch {
                    fputs("probe stranger: could not close the signal log: \(error)\n", stderr)
                }
            }
        }
        source.resume()
        sources.append(source)
    }
    say("READY \(ProcessInfo.processInfo.processIdentifier)")
    dispatchMain()
}

private func olderBuildTakeOver(pidFile: URL, selfPid: Int32, wait: Double) {
    if let text = try? String(contentsOf: pidFile, encoding: .utf8),
       let oldPid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
       oldPid != selfPid, kill(oldPid, 0) == 0
    {
        kill(oldPid, SIGTERM)
        let deadline = ContinuousClock.now + .seconds(wait)
        while kill(oldPid, 0) == 0, ContinuousClock.now < deadline {
            usleep(25000)
        }
    }
    do {
        try "\(selfPid)".write(to: pidFile, atomically: true, encoding: .utf8)
    } catch {
        fputs("probe copy: could not write its pid file: \(error)\n", stderr)
        exit(1)
    }
}
