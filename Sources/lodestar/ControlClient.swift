import Foundation
import LodestarConfig

enum ControlClient {
    static let verbs: Set<String> = ["go", "web", "layout", "breath", "state", "draft", "transcribe"]

    static func run(_ arguments: [String]) -> Never {
        let wantsJSON = arguments.contains("--json")
        let verb = arguments.filter { $0 != "--json" }
        // Parakeet's first load on a Mac compiles it for the Neural Engine, about 30 s, so transcribe waits longer.
        let timeout = verb.first == "transcribe" ? 90 : 15
        guard let reply = ControlSocket.ask(verb, timeout: timeout) else {
            FileHandle.standardError.write(Data(
                "✕ lodestar is not running — start it and try again\n".utf8,
            ))
            exit(69)
        }
        let ok = reply["ok"] as? Bool ?? false
        if !wantsJSON, let message = reply["message"] as? String ?? reply["error"] as? String {
            let line = ok ? message : "✕ \(message)"
            let handle = ok ? FileHandle.standardOutput : FileHandle.standardError
            handle.write(Data((line + "\n").utf8))
        } else if let data = try? JSONSerialization.data(
                      withJSONObject: reply, options: [.prettyPrinted, .sortedKeys],
                  ),
                  let text = String(data: data, encoding: .utf8)
        {
            print(text)
        }
        exit(ok ? 0 : 1)
    }
}
