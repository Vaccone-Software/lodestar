import AppKit
import LodestarCore
import LodestarEngine
import LodestarRecords
import LodestarShell
import Stoic
import StoicTime

final class StandCueController {
    var enabled: () -> Bool = { true }
    var minutes: () -> Int = { 30 }
    var quiet: () -> Bool = { true }
    var draftOpen: () -> Bool = { false }
    var lastKeyAt: () -> Date = { .distantPast }
    var show: (_ sentence: String, _ detail: String, _ share: Double) -> Void = { _, _, _ in }
    var hide: (_ sentence: String) -> Void = { _ in }
    private var cue = StandCue()
    private var shown: (sentence: String, at: Date)?
    private var timer: Task<Void, Never>?
    private var monitors: [Any] = []
    private var observer: NSObjectProtocol?
    private var seenKeyAt = Date.distantPast
    private var lastMonitorInput = Date.distantPast
    private var activeApp: (pid: pid_t, since: Date)?
    private var draftWasOpen = false
    private var settle: Task<Void, Never>?
    private var pending: (index: Int, at: Date)?

    func start() {
        guard timer == nil else { return }
        timer = onMain(every: .seconds(5), label: "walk.cue") { [weak self] in
            guard let self else { return true }
            if !SessionActivity.shared.isQuiet {
                tick()
            }
            return false
        }
        followPointer(enabled())
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.activated(app)
        }
        activeApp = FrontmostApp.shared.current.map { ($0.pid, Moment.now.date) }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        followPointer(false)
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observer = nil
    }

    var followsPointer: Bool {
        !monitors.isEmpty
    }

    private func followPointer(_ on: Bool) {
        guard on != followsPointer else { return }
        guard on else {
            for monitor in monitors {
                NSEvent.removeMonitor(monitor)
            }
            monitors = []
            return
        }
        for mask: NSEvent.EventTypeMask in [[.leftMouseDown, .rightMouseDown, .otherMouseDown], [.scrollWheel]] {
            if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
                guard let self else { return }
                let now = Moment.now.date
                guard now.timeIntervalSince(lastMonitorInput) >= 1, let cg = event.cgEvent, Coach.isHumanOrigin(
                    sourceStateID: cg.getIntegerValueField(.eventSourceStateID),
                    postingPID: cg.getIntegerValueField(.eventSourceUnixProcessID),
                ) else { return }
                lastMonitorInput = now
                input(at: now)
            }) {
                monitors.append(monitor)
            }
        }
    }

    func keyPressed() {
        let time = Moment.now.date
        OffTap.run { [weak self] in self?.input(at: time) }
    }

    private func input(at time: Date) {
        if let shown, time.timeIntervalSince(shown.at) > 1 {
            hide(shown.sentence)
            self.shown = nil
        }
        let previous = cue.lastInput
        if cue.input(at: time) {
            settleTaken(breakStartedAt: previous, endedAt: time)
        }
    }

    private func activated(_ app: NSRunningApplication?) {
        activated(pid: app?.processIdentifier)
    }

    func activated(pid: pid_t?) {
        let time = Moment.now.date
        defer { activeApp = pid.map { ($0, time) } }
        guard let pid, pid != getpid(),
              let previous = activeApp, previous.pid != pid,
              time.timeIntervalSince(previous.since) >= cue.settings.dwell else { return }
        offer(.appSwitch)
    }

    func tick() {
        let enabled = enabled()
        if timer != nil {
            followPointer(enabled)
        }
        guard enabled else { return }
        if cue.settings.after != TimeInterval(minutes() * 60) {
            refreshSettings()
        }
        let key = lastKeyAt()
        if key > seenKeyAt {
            seenKeyAt = key
            input(at: key)
        }
        let open = draftOpen()
        if open {
            input(at: Moment.now.date)
        }
        if draftWasOpen, !open {
            offer(.draft)
        }
        draftWasOpen = open
        if let pending, Moment.now.date.timeIntervalSince(pending.at) > 600, cue.elapsed(at: Moment.now.date) > 0 {
            Log.info("stand", ["cue": pending.index, "taken": false])
            self.pending = nil
        }
        let now = Moment.now.date
        if !open, cue.isDueForFallback(at: now), quiet(), let given = cue.check(at: now) {
            present(given)
        }
    }

    private func offer(_ kind: StandCue.Boundary) {
        guard enabled(), let due = cue.dueAt(), Moment.now.date >= due, cue.elapsed(at: Moment.now.date) > 0 else { return }
        settle?.cancel()
        settle = onMain(after: .seconds(3)) { [weak self] in
            guard let self, enabled(), quiet(), !self.draftOpen(),
                  Moment.now.date.timeIntervalSince(self.lastKeyAt()) >= 2.5,
                  let given = cue.boundary(kind, at: Moment.now.date) else { return }
            present(given)
        }
    }

    private func refreshSettings() {
        var settings = StandCue.Settings()
        settings.after = TimeInterval(minutes() * 60)
        cue = StandCue(settings: settings)
    }

    private func present(_ given: StandCue.Cue) {
        let sentence = StandCue.sentence(minutes: given.minutes)
        show(sentence, StandCue.instruction, given.share)
        shown = (sentence, Moment.now.date)
        pending = (given.index, Moment.now.date)
        Log.info("stand", ["cue": given.index, "minutes": given.minutes, "via": given.via.rawValue])
    }

    private func settleTaken(breakStartedAt start: Date?, endedAt end: Date) {
        guard let pending, let start else { return }
        let after = start.timeIntervalSince(pending.at)
        if after <= 600 {
            Log.info("stand", ["cue": pending.index, "taken": true, "after s": Int(max(0, after)),
                               "break s": Int(end.timeIntervalSince(start))])
        } else {
            Log.info("stand", ["cue": pending.index, "taken": false])
        }
        self.pending = nil
    }
}
