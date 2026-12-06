public import StoicProcess
import Foundation
import Stoic
import Synchronization

public enum Programs {
    public static var environment: [String: String] {
        ProcessEnvironment.current
    }

    public static func quiet(_ executable: String, _ arguments: [String]) -> Command {
        Command(executable, arguments, environment: environment, output: .discard, errors: .discard)
    }

    public static func runBlocking(_ command: Command, timeout: Duration,
                                   keepingLast: Int = 64 * 1024, label: String? = nil,
                                   ambient: Ambient = .current) -> Result<ProcessResult, any Error>
    {
        let outcome = Mutex<Result<ProcessResult, any Error>?>(nil)
        let finished = DispatchSemaphore(value: 0)
        Task(priority: .medium) {
            let result: Result<ProcessResult, any Error>
            do {
                result = try await .success(withAmbient({ $0 = ambient }) {
                    try await ChildProcess.run(command, timeout: timeout, keepingLast: keepingLast,
                                               options: ChildProcess.Options(label: label))
                })
            } catch {
                result = .failure(error)
            }
            outcome.withLock { $0 = result }
            finished.signal()
        }
        finished.wait()
        return outcome.withLock { $0 } ?? .failure(CancellationError())
    }
}
