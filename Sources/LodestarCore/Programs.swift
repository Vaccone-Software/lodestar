public import StoicProcess
import Foundation
import Stoic

public enum Programs {
    public static var environment: [String: String] {
        ProcessEnvironment.current
    }

    public static func quiet(_ executable: String, _ arguments: [String]) -> Command {
        Command(executable, arguments, environment: environment, output: .discard, errors: .discard)
    }

    public static func runBlocking(_ command: Command, timeout: Duration,
                                   keepingLast: Int = 64 * 1024, label: String? = nil) -> Result<ProcessResult, any Error>
    {
        let name = label ?? (command.executable as NSString).lastPathComponent
        let options = ChildProcess.Options(label: label)
        let stopping = options.stopGrace + options.killWait + options.drainGrace + .seconds(1)
        do throws(PolicyError<any Error>) {
            return try .success(Stoic.runBlocking(timeout: timeout + .seconds(1), label: "program.\(name)", backstop: stopping) {
                try await ChildProcess.run(command, timeout: timeout, keepingLast: keepingLast, options: options)
            })
        } catch {
            return .failure(error.failure ?? error)
        }
    }
}
