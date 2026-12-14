import Foundation
import LodestarCore
import StoicProcess

/// A setsid child survives launchd's kickstart -k and bootout of this job; it must not inherit ignored SIGTERM.
package enum DetachedProcess {
    @discardableResult
    package static func spawn(_ arguments: [String]) -> ChildProcess? {
        guard let program = arguments.first else { return nil }
        let command = Command(program, Array(arguments.dropFirst()), environment: Programs.environment,
                              output: .inherit, errors: .inherit, lifetime: .detached)
        do {
            return try ChildProcess.start(command)
        } catch {
            Log.error("detached spawn failed", ["program": program, "error": "\(error)"])
            return nil
        }
    }

    package static func onFailure(of child: ChildProcess, _ ended: @escaping @MainActor (ProcessExit) -> Void) {
        Task(priority: .utility) {
            let exit: ProcessExit
            do {
                exit = try await child.waitForExit()
            } catch {
                return
            }
            guard !exit.succeeded else { return }
            await MainActor.run { ended(exit) }
        }
    }
}
