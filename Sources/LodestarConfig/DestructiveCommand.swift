public enum DestructiveCommand {
    public enum Verdict: Equatable, Sendable {
        case proceed
        case help
        case refused(String)
    }

    private struct Command {
        let words: [String]
        let options: Set<String>
    }

    private static let commands = [
        Command(words: ["observations", "clear"], options: ["--logbook", "--habits", "--health"]),
        Command(words: ["clipboard", "clear"], options: []),
        Command(words: ["reset-config"], options: []),
        Command(words: ["uninstall"], options: ["--dry-run", "--purge"]),
    ]

    private static let help: Set<String> = ["--help", "-h", "help"]

    public static func verdict(on arguments: [String]) -> Verdict {
        guard let command = commands.first(where: { $0.words.allSatisfy(arguments.contains) }) else { return .proceed }
        if arguments.contains(where: help.contains) {
            return .help
        }
        let known = command.options.union(command.words)
        guard let stray = arguments.first(where: { !known.contains($0) }) else { return .proceed }
        let choices = command.options.sorted().joined(separator: " or ")
        return .refused("\(command.words.joined(separator: " ")) does not take \(stray)" + (choices.isEmpty ? "" : ", only \(choices)"))
    }
}
