import AppKit
import Foundation
import LodestarCore
import StoicProcess

struct UninstallPlan {
    struct Step {
        let name: String
        let work: () -> [String]

        init(name: String, run: @escaping () -> Void) {
            self.name = name
            work = { run(); return [] }
        }

        static func reporting(_ name: String, work: @escaping () -> [String]) -> Step {
            Step(name: name, work: work)
        }

        private init(name: String, work: @escaping () -> [String]) {
            self.name = name
            self.work = work
        }

        @discardableResult
        func run() -> [String] {
            work()
        }
    }

    let steps: [Step]
    let kept: [URL]

    struct World {
        var agentPlist: URL
        var bundles: [URL]
        var links: [URL]
        var alertSound: URL
        var alertSelected: Bool
        var dataRoots: [URL]
        var keychainItems: String
        var pidFile: URL
        var lockFile: URL
        var bundleID: String
        var browserToRestore: String?
        var exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }

        var instance: SingleInstance.Files {
            .init(lock: lockFile, pid: pidFile)
        }
    }

    struct Actions {
        var remove: (URL) -> Void = { try? FileManager.default.removeItem(at: $0) }
        var restoreBrowser: () -> Void = {}
        var forgetPermissions: (String) -> Void = UninstallPlan.forgetPermissions
        var resetAlertSelection: () -> Void = AlertSound.resetSelection
        var stopAgent: () -> Void = UninstallPlan.stopAgent
        var stopInstance: (SingleInstance.Files) -> Void = { UninstallPlan.stopInstance($0) }
        var awaitInstanceExit: (SingleInstance.Files) -> Bool = { UninstallPlan.awaitInstanceExit($0) }
        var deleteKeys: () -> [String] = UninstallPlan.deleteKeys
    }

    static func make(world: World, purge: Bool, actions: Actions = Actions()) -> UninstallPlan {
        var steps: [Step] = []
        if let browser = world.browserToRestore {
            steps.append(Step(name: "restore \(browser) as your default browser", run: actions.restoreBrowser))
        }
        // While the bundle still exists: tccutil looks the identifier up through it.
        steps.append(Step(name: "ask macOS to forget Lodestar's permissions") {
            actions.forgetPermissions(world.bundleID)
        })
        if world.exists(world.alertSound) {
            let name = world.alertSelected
                ? "remove the Lodestar alert sound and return the alert to the Mac's default"
                : "remove the Lodestar alert sound"
            steps.append(Step(name: name) {
                if world.alertSelected {
                    actions.resetAlertSelection()
                }
                actions.remove(world.alertSound)
            })
        }
        for link in world.links where world.exists(link) {
            steps.append(Step(name: "remove \(link.path)") { actions.remove(link) })
        }
        for bundle in world.bundles where world.exists(bundle) {
            steps.append(Step(name: "remove \(bundle.path)") { actions.remove(bundle) })
        }
        if purge {
            if world.exists(world.pidFile) {
                steps.append(.reporting("stop the running Lodestar, so it cannot save over what is removed") {
                    actions.stopInstance(world.instance)
                    return actions.awaitInstanceExit(world.instance)
                        ? [] : ["Lodestar is still running and may write files again when it quits; quit it, then run lodestar uninstall --purge again"]
                })
            }
            for root in world.dataRoots where world.exists(root) {
                steps.append(Step(name: "remove \(root.path)") { actions.remove(root) })
            }
            if !world.keychainItems.isEmpty {
                steps.append(.reporting("remove Lodestar's keys from your login keychain (\(world.keychainItems))",
                                        work: actions.deleteKeys))
            }
        }
        if world.exists(world.agentPlist) {
            steps.append(Step(name: "remove \(world.agentPlist.path)") { actions.remove(world.agentPlist) })
        }
        steps.append(Step(name: "stop Lodestar") {
            actions.stopAgent()
            actions.stopInstance(world.instance)
        })
        return UninstallPlan(steps: steps, kept: purge ? [] : world.dataRoots)
    }

    static let agentLabel = "com.vaccone.lodestar"

    static func world() -> World {
        let home = Paths.userHome
        var bundles: [URL] = []
        let running = Bundle.main.bundleURL
        if running.path.hasSuffix("lodestar.app"), !running.path.contains("/AppTranslocation/") {
            bundles.append(running.standardizedFileURL)
        }
        for known in [home.appendingPathComponent("Applications/lodestar.app"),
                      URL(fileURLWithPath: "/Applications/lodestar.app")]
            where !bundles.contains(known.standardizedFileURL)
        {
            bundles.append(known.standardizedFileURL)
        }
        let (config, _) = Config.load()
        let browser: String? = config.webHandleClicks ? restoreTarget(config)
            .map { $0.deletingPathExtension().lastPathComponent } : nil
        return World(
            agentPlist: home.appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist"),
            bundles: bundles,
            links: ["/opt/homebrew/bin/lodestar", "/usr/local/bin/lodestar"]
                .filter(CLILink.isLodestars).map { URL(fileURLWithPath: $0) },
            alertSound: AlertSound.installed,
            alertSelected: AlertSound.isSelected(AlertSound.installed, selection: AlertSound.currentSelection()),
            dataRoots: [Paths.config, Paths.data]
                + (Bundle.main.bundleIdentifier.map {
                    [home.appendingPathComponent("Library/Caches/\($0)", isDirectory: true)]
                } ?? []),
            keychainItems: keychainItemsNote,
            pidFile: Paths.pidFile,
            lockFile: Paths.lockFile,
            bundleID: Bundle.main.bundleIdentifier ?? agentLabel,
            browserToRestore: browser,
        )
    }

    static func live(purge: Bool) -> UninstallPlan {
        let (config, _) = Config.load()
        var actions = Actions()
        if let browser = restoreTarget(config) {
            actions.restoreBrowser = { handBrowserRole(to: browser) }
        }
        return make(world: world(), purge: purge, actions: actions)
    }

    private static func restoreTarget(_ config: Config) -> URL? {
        ClickRouter.handoffBrowser(config.webDefault.bundleID)
            .flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            ?? ClickHandler.discoverBrowser()
    }

    private static func handBrowserRole(to browser: URL) {
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.setDefaultApplication(at: browser, toOpenURLsWithScheme: "https") { _ in
            NSWorkspace.shared.setDefaultApplication(at: browser, toOpenURLsWithScheme: "http") { _ in
                done.signal()
            }
        }
        _ = done.wait(timeout: .now() + 5)
    }

    private static func forgetPermissions(_ bundleID: String) {
        run("/usr/bin/tccutil", ["reset", "All", bundleID])
    }

    static var keychainItemsNote: String {
        "\(Vault.keychainService): " + Vault.RingName.allCases.map(\.rawValue).joined(separator: ", ")
    }

    static func deleteKeys() -> [String] {
        let vault: Vault
        do {
            vault = try Vault.system()
        } catch {
            return ["could not reach the login keychain (\(error)); delete the \(Vault.keychainService) items in Keychain Access"]
        }
        return vault.eraseAllKeys().compactMap { erasure in
            erasure.failure.map { "the \(erasure.ring.rawValue) key is still in your login keychain (\($0)); delete "
                + "\(erasure.ring.custodyName) under \(Vault.keychainService) in Keychain Access"
            }
        }
    }

    private static func stopAgent() {
        run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(agentLabel)"])
    }

    static func stopInstance(_ files: SingleInstance.Files, processes: any InstanceProcesses = SystemProcesses()) {
        SingleInstance.stopRunningCopy(files: files, processes: processes)
    }

    static func awaitInstanceExit(_ files: SingleInstance.Files, processes: any InstanceProcesses = SystemProcesses()) -> Bool {
        SingleInstance.awaitNoRunningCopy(files: files, processes: processes)
    }

    private static func run(_ executable: String, _ arguments: [String]) {
        do {
            let result = try SystemEvents.run(Programs.quiet(executable, arguments), timeout: .seconds(10))
            if !result.succeeded {
                Log.error("uninstall", ["step": URL(fileURLWithPath: executable).lastPathComponent,
                                        "exit": result.timedOut ? "timed out" : "\(result.exit.map(String.init(describing:)) ?? "unknown")"])
            }
        } catch is SystemEvents.Held {
            return
        } catch {
            Log.error("uninstall", ["step": URL(fileURLWithPath: executable).lastPathComponent, "error": "\(error)"])
        }
    }

    static let closing = "If Lodestar still appears in Privacy & Security, remove it there."
}

/// ProcessType Interactive: without it launchd runs the job as a daemon, clamping every thread to priority 20.
enum LoginAgent {
    /// Package managers remove the app before replacing it, so wait before treating a missing app as uninstalled.
    static let patience = 120

    static func stub(patience: Int = patience) -> String {
        """
        if [ -x "$1" ]; then exec "$1"; fi
        waited=0
        while [ "$waited" -lt \(patience) ]; do
            /bin/sleep 1
            waited=$((waited + 1))
            if [ -x "$1" ]; then exec "$1"; fi
        done
        plist="$HOME/Library/LaunchAgents/\(UninstallPlan.agentLabel).plist"
        sound="$HOME/Library/Sounds/\(AlertSound.name).aiff"
        if [ "$(defaults read -g \(AlertSound.selectionKey) 2>/dev/null)" = "$sound" ]; then
            defaults delete -g \(AlertSound.selectionKey)
        fi
        rm -f "$plist" "$sound"
        launchctl bootout "gui/$(id -u)/\(UninstallPlan.agentLabel)"
        exit 0
        """
    }

    static func job(binary: String, patience: Int = patience) -> [String: Any] {
        [
            "Label": UninstallPlan.agentLabel,
            "ProgramArguments": ["/bin/sh", "-c", stub(patience: patience), "lodestar", binary],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 10,
            "ProcessType": "Interactive",
        ]
    }

    /// launchd keeps the definition a job was loaded with; reload it, retrying while the old process holds the label.
    static let reload = """
    launchctl bootout "gui/$(id -u)/\(UninstallPlan.agentLabel)" 2>/dev/null
    tries=0
    until launchctl bootstrap "gui/$(id -u)" "$1" 2>/dev/null; do
        tries=$((tries + 1))
        if [ "$tries" -ge 60 ]; then exit 1; fi
        /bin/sleep 1
    done
    """
}

extension LoginAgent {
    enum State: Equatable {
        case loaded(pid: pid_t)
        case notLoaded
        case unknown(String)
    }

    static let notLoadedStatus: Int32 = 113

    static func state(exitStatus: Int32, output: String?) -> State {
        if exitStatus == notLoadedStatus {
            return .notLoaded
        }
        guard exitStatus == 0 else { return .unknown("launchctl list exited \(exitStatus)") }
        guard let output else { return .unknown("launchctl list printed what could not be read") }
        for line in output.split(separator: "\n") where line.contains("\"PID\"") {
            if let pid = Int32(line.filter(\.isNumber)) {
                return .loaded(pid: pid)
            }
        }
        return .loaded(pid: 0)
    }

    enum Readoption: Equatable {
        case nothing
        case reload(agentPid: pid_t)
        case kickstart(agentPid: pid_t)
        case bootstrap
        case unreadable(String)
    }

    static func readoption(state: State, definitionChanged: Bool, me: pid_t) -> Readoption {
        switch state {
        case let .unknown(why): return .unreadable(why)
        case .notLoaded: return .bootstrap
        case let .loaded(pid):
            if definitionChanged {
                return .reload(agentPid: pid)
            }
            return pid == me ? .nothing : .kickstart(agentPid: pid)
        }
    }

    enum SuccessorStart: Equatable {
        case restartJob
        case launchApp
    }

    static func successorStart(state: State, me: pid_t) -> SuccessorStart {
        if case let .loaded(pid) = state, pid == me {
            return .restartJob
        }
        return .launchApp
    }

    static func restart(uid: uid_t) -> [String] {
        ["/bin/launchctl", "kickstart", "-k", "gui/\(uid)/\(UninstallPlan.agentLabel)"]
    }
}

enum CLILink {
    enum Outcome: Equatable {
        case current
        case created
        case replaced(was: String)
        case leftAlone(String)
        case failed(String)
    }

    private static let bundleBinarySuffix = "/lodestar.app/contents/macos/lodestar"

    /// Compared case-insensitively: the boot volume ignores case.
    private static func isBundleBinary(_ destination: String) -> Bool {
        destination.lowercased().hasSuffix(bundleBinarySuffix)
    }

    static func isLodestars(_ path: String) -> Bool {
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return false }
        return isBundleBinary(destination)
    }

    static func maintain(link: String, target: String, fileManager: FileManager = .default) -> Outcome {
        var info = stat()
        guard lstat(link, &info) == 0 else {
            if errno == ENOENT {
                return place(target, at: link, replacing: nil)
            }
            return .failed("could not look at \(link): \(String(cString: strerror(errno)))")
        }
        guard (info.st_mode & S_IFMT) == S_IFLNK else { return .leftAlone("it is not a link") }
        let destination: String
        do {
            destination = try fileManager.destinationOfSymbolicLink(atPath: link)
        } catch {
            return .failed("could not read the link: \(error)")
        }
        if destination == target {
            return .current
        }
        let resolved = URL(fileURLWithPath: destination, relativeTo: URL(fileURLWithPath: link).deletingLastPathComponent()).path
        if isBundleBinary(destination) || !fileManager.fileExists(atPath: resolved) {
            return place(target, at: link, replacing: destination)
        }
        return .leftAlone("it links to \(destination)")
    }

    private static func place(_ target: String, at link: String, replacing was: String?) -> Outcome {
        let beside = link + ".lodestar-new"
        unlink(beside)
        guard symlink(target, beside) == 0 else {
            return .failed("could not make the link: \(String(cString: strerror(errno)))")
        }
        guard rename(beside, link) == 0 else {
            let why = String(cString: strerror(errno))
            unlink(beside)
            return .failed("could not put the link in place: \(why)")
        }
        return was.map { .replaced(was: $0) } ?? .created
    }
}

/// A setsid child survives launchd's kickstart -k and bootout of this job; it must not inherit ignored SIGTERM.
enum DetachedProcess {
    @discardableResult
    static func spawn(_ arguments: [String]) -> ChildProcess? {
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

    static func onFailure(of child: ChildProcess, _ ended: @escaping @MainActor (ProcessExit) -> Void) {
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
