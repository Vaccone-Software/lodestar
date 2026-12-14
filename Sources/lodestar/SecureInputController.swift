import AppKit
import Carbon
import LodestarCore
import LodestarShell
import LodestarWindows

final class SecureInputController {
    var read: () -> SecureInputNotice.Sample = SecureInputProbe.sample
    var show: (_ holder: SecureInputNotice.Holder, _ onClick: @escaping () -> Void) -> Void = { _, _ in }
    var hide: (_ keysBack: Bool) -> Void = { _ in }
    var bringForward: (Int32) -> Void = { pid in
        if let app = NSRunningApplication(processIdentifier: pid) {
            SystemEvents.activate(app)
        }
    }

    static let interval: TimeInterval = 0.5
    private var notice = SecureInputNotice(ownPID: ProcessInfo.processInfo.processIdentifier)
    private var timer: Timer?
    private var running = false
    private var activityToken: UUID?

    func start() {
        guard !running else { return }
        running = true
        if !SessionActivity.shared.isQuiet {
            startTimer()
        }
        if activityToken == nil {
            activityToken = SessionActivity.shared.observe { [weak self] quiet in
                DispatchQueue.main.async {
                    guard let self, self.running else { return }
                    if quiet {
                        self.timer?.invalidate()
                        self.timer = nil
                    } else {
                        self.startTimer()
                    }
                }
            }
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        running = false
        if let token = activityToken {
            SessionActivity.shared.remove(token)
            activityToken = nil
        }
        timer?.invalidate()
        timer = nil
    }

    deinit { stop() }

    func tick() {
        switch notice.sample(read()) {
        case let .show(holder):
            Log.info("secure input", ["notice": "shown"])
            show(holder) { [weak self] in self?.bringForward(holder.pid) }
        case let .hide(keysBack):
            Log.info("secure input", ["notice": keysBack ? "ended" : "quiet"])
            hide(keysBack)
        case .none:
            break
        }
    }
}

enum SecureInputProbe {
    static func sample() -> SecureInputNotice.Sample {
        guard IsSecureEventInputEnabled() else {
            return .init(on: false, holder: nil, frontPID: nil, screenLocked: false)
        }
        let front = FrontmostApp.shared.current?.pid
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        let locked = (session["CGSSessionScreenIsLocked"] as? Int ?? 0) != 0
        let holder = (session["kCGSSessionSecureInputPID"] as? Int).flatMap { pid -> SecureInputNotice.Holder? in
            guard let app = NSRunningApplication(processIdentifier: pid_t(pid)) else { return nil }
            return .init(pid: pid_t(pid), name: app.localizedName ?? "An app", bundleID: app.bundleIdentifier)
        }
        return .init(on: true, holder: holder, frontPID: front, screenLocked: locked)
    }
}
