import AppKit
import EventKit
import LodestarConfig
import LodestarCore
import LodestarRecords
import LodestarShell
import LodestarWindows
import Stoic
import StoicTime

final class MeetingController: NSObject {
    var config = Config() {
        didSet { reconcile() }
    }

    var openWeb: ((String, BrowserProfile) -> Void)?
    var resolveWeb: ((String) -> (profile: BrowserProfile, label: String)?)?
    var setEnabled: ((Bool) -> String?)?
    var observations: ObservationStore?
    var suppressed: () -> Bool = { false }
    var loadSpent: () -> Set<String> = { [] }
    var saveSpent: (Set<String>) -> Void = { _ in }

    private lazy var store = EKEventStore()
    private var storeObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var tick: Task<Void, Never>?
    private var countdown: Timer?
    private var occurrences: [Meetings.Occurrence] = []
    private var offered: Set<String> = []
    private lazy var access = StateMachine(MeetingAccess.self, initial: .init()) { [weak self] effect in
        self?.perform(effect)
    }

    private var refreshing = false
    private var session = 0
    private var refreshOwed = false
    private let pendingRefresh = TaskSlot<Void, any Error>(label: "meetings.refresh")
    private var grantPoll: Task<Void, Never>?
    var flash: ((String) -> Void)?
    var onChipShown: () -> Void = {}
    var starNote: StarNote?

    private(set) var current: Meetings.Candidate?

    private let panel = Ceramic.makePanel(level: .floating)
    private let root = NSView()
    let recess = Recess()
    private var hover: RecessHover?
    private var shown: (key: String, lit: Bool, quiet: Bool)?
    private let prime = KeyablePanel(
        contentRect: BarTheme.unplaced,
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true,
    )
    private let primeRoot = NSView()
    private static let primeWidth = BarTheme.measure + Grid.margin * 2
    private static let primeText = BarTheme.measure

    override init() {
        super.init()
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
        Movable.enable(panel)
        _ = Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
        recess.mayRecede = { [weak self] in !(self?.chipLit ?? false) }
        recess.wakesOnKey = { [weak self] in !(self?.chipQuiet ?? false) }
        recess.onChange = { [weak self] in self?.root.redrawAll() }
        hover = RecessHover(root, recess: recess)
        prime.level = .modalPanel
        prime.isOpaque = false
        prime.backgroundColor = .clear
        prime.isReleasedWhenClosed = false
        prime.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        SoftShadow.host(primeRoot, in: prime, cornerRadius: BarTheme.surfaceRadius)
        Movable.enable(prime)
        _ = Ceramic.installPane(in: primeRoot, cornerRadius: BarTheme.surfaceRadius)
        prime.onKeyDown = { [weak self] event in
            guard let self, let key = Keys.name(for: Int64(event.keyCode)),
                  prime.isVisible, prime.isKeyWindow else { return false }
            switch key {
            case "return", "space": allowPressed(); return true
            case "escape": notNowPressed(); return true
            default: return true
            }
        }
    }

    var chipVisible: Bool {
        panel.isVisible
    }

    var chipLit: Bool {
        current.map { Self.stub(for: $0.phase).lit } ?? false
    }

    var chipQuiet: Bool {
        current.map { Self.stub(for: $0.phase).quiet } ?? false
    }

    private func hideChip() {
        starNote?.surfaceHidden(panel)
        panel.orderOut(nil)
        shown = nil
        face = nil
        recess.stop()
    }

    var inProgress: Bool {
        Meetings.inProgress(occurrences: occurrences, now: Moment.now.date)
    }

    func calendarNames() -> [String] {
        guard authorized else { return [] }
        var names = Set<String>()
        for calendar in store.calendars(for: .event) {
            names.insert(calendar.title)
            if let account = calendar.source?.title {
                names.insert(account)
            }
        }
        return names.sorted()
    }

    var authorization: EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .event)
    }

    private var authorized: Bool {
        if #available(macOS 14.0, *) {
            return authorization == .fullAccess
        }
        return authorization == .authorized
    }

    private func reconcile() {
        access.send(seen)
    }

    private var seen: MeetingAccess.Event {
        guard config.meetingsEnabled else { return .switchedOff }
        if authorized {
            return .granted
        }
        return authorization == .notDetermined ? .undecided : .refused
    }

    private func perform(_ effect: MeetingAccess.Effect) {
        switch effect {
        case .start:
            grantPoll?.cancel(); grantPoll = nil
            prime.orderOut(nil)
            start()
        case .stop: stop()
        case .watch: pollForGrant()
        case .prime: showPrime()
        case .tell:
            Log.error("meetings: enabled but calendar access is denied")
            flash?("Meetings need calendar access. Allow Lodestar under "
                + "Privacy and Security, Calendars.")
        }
    }

    private func pollForGrant() {
        guard grantPoll == nil else { return }
        grantPoll = onMain(every: .seconds(2.5), label: "meetings.calendar-grant") { [weak self] in
            guard let self else { return true }
            guard config.meetingsEnabled else {
                grantPoll = nil
                return true
            }
            guard authorized else { return false }
            grantPoll = nil
            Log.info("meetings", ["calendar-access": "granted"])
            reconcile()
            return true
        }
    }

    private func start() {
        guard storeObserver == nil else { return }
        storeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main,
        ) { [weak self] _ in
            guard let self else { return }
            pendingRefresh.settle(for: self, after: .seconds(1)) { $0.refresh() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main,
        ) { [weak self] _ in self?.refresh() }
        tick = onMain(every: .seconds(300), label: "meetings.refresh") { [weak self] in
            guard let self else { return true }
            refresh()
            return false
        }
        refresh()
    }

    func advanceCountdown(now: Date = Moment.now.date) {
        guard let standing = current else {
            evaluate()
            return
        }
        guard now < standing.occurrence.end, chipVisible || suppressed() else { evaluate(); return }
        let phase = Meetings.phase(untilStart: standing.occurrence.start.timeIntervalSince(now))
        if phase != standing.phase {
            let updated = Meetings.Candidate(occurrence: standing.occurrence, phase: phase)
            current = updated
            if !suppressed() {
                render(updated)
            }
        }
        scheduleCountdown(now: now)
    }

    private func scheduleCountdown(now: Date = Moment.now.date) {
        countdown?.invalidate()
        countdown = nil
        let delay: TimeInterval
        if let standing = current {
            let untilStart = standing.occurrence.start.timeIntervalSince(now)
            let untilEnd = standing.occurrence.end.timeIntervalSince(now)
            if untilEnd <= 0 {
                delay = 0.1
            } else if untilStart > 0, untilStart <= 60 {
                let fractional = untilStart.truncatingRemainder(dividingBy: 1)
                delay = max(0.2, fractional > 0.05 ? fractional : 1.0)
            } else if untilStart > 60 {
                let rem = untilStart.truncatingRemainder(dividingBy: 60)
                delay = max(0.5, rem > 0.05 ? rem : 60.0)
            } else {
                let elapsed = -untilStart
                let nextMinute = 60.0 - elapsed.truncatingRemainder(dividingBy: 60)
                delay = max(0.5, min(untilEnd, nextMinute > 0.05 ? nextMinute : 60.0))
            }
        } else {
            let lead = TimeInterval(Meetings.leadMinutes * 60)
            let spent = loadSpent()
            let nextBoundary = occurrences
                .filter { !spent.contains($0.key) && $0.end > now }
                .map { $0.start.addingTimeInterval(-lead).timeIntervalSince(now) }
                .filter { $0 > 0 }
                .min()
            guard let nextBoundary else { return }
            delay = max(0.5, nextBoundary)
        }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.advanceCountdown()
        }
        timer.tolerance = delay >= 10 ? min(1.0, delay * 0.05) : 0.05
        RunLoop.main.add(timer, forMode: .common)
        countdown = timer
    }

    private func stop() {
        if let storeObserver {
            NotificationCenter.default.removeObserver(storeObserver)
        }
        storeObserver = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
        tick?.cancel(); tick = nil
        countdown?.invalidate(); countdown = nil
        pendingRefresh.cancel()
        grantPoll?.cancel(); grantPoll = nil
        session += 1
        refreshOwed = false
        occurrences = []
        current = nil
        hideChip()
        prime.orderOut(nil)
    }

    lazy var fetching: (Date) -> [Meetings.Occurrence] = { [store] now in Self.fetch(from: store, around: now) }

    static func isHeld(allDay: Bool, status: EKEventStatus) -> Bool {
        !allDay && status != .canceled
    }

    private static func fetch(from store: EKEventStore, around now: Date) -> [Meetings.Occurrence] {
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-12 * 3600),
            end: now.addingTimeInterval(24 * 3600), calendars: nil,
        )
        return store.events(matching: predicate)
            .compactMap { event in
                guard isHeld(allDay: event.isAllDay, status: event.status) else { return nil }
                if let me = event.attendees?.first(where: { $0.isCurrentUser }),
                   me.participantStatus == .declined
                {
                    return nil
                }
                guard let link = Meetings.sniff(url: event.url?.absoluteString,
                                                location: event.location,
                                                notes: event.notes) else { return nil }
                return Meetings.Occurrence(
                    eventID: event.eventIdentifier ?? event.calendarItemIdentifier,
                    title: event.title ?? "meeting",
                    start: event.startDate, end: event.endDate,
                    link: link,
                    calendar: event.calendar?.title,
                    account: event.calendar?.source?.title,
                    people: event.attendees.flatMap { $0.isEmpty ? nil : $0.count },
                )
            }
    }

    private func refresh() {
        guard !refreshing else {
            refreshOwed = true
            return
        }
        refreshing = true
        let fetch = fetching
        let now = Moment.now.date
        let session = session
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fetched = fetch(now)
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshing = false
                if self.refreshOwed {
                    self.refreshOwed = false
                    self.refresh()
                }
                guard self.session == session else { return }
                self.occurrences = fetched
                if !fetched.isEmpty {
                    self.saveSpent(Meetings.prune(spent: self.loadSpent(), keeping: fetched))
                    self.offered.formIntersection(fetched.map(\.key))
                }
                self.evaluate()
            }
        }
    }

    private func evaluate() {
        let now = Moment.now.date
        let candidate = Meetings.candidate(occurrences: occurrences, now: now,
                                           leadMinutes: Meetings.leadMinutes,
                                           spent: loadSpent())
        current = candidate
        defer { scheduleCountdown(now: now) }
        guard let candidate, !suppressed() else {
            hideChip()
            return
        }
        if !offered.contains(candidate.occurrence.key) {
            offered.insert(candidate.occurrence.key)
            let resolved = resolve(candidate.occurrence)
            observations?.meetingChip(action: "offered",
                                      provider: candidate.occurrence.link.provider.rawValue,
                                      decider: resolved.deciderLabel)
        }
        render(candidate)
    }

    private struct Resolved {
        let profile: BrowserProfile?
        let profileLabel: String
        let deciderLabel: String
    }

    private func resolve(_ occurrence: Meetings.Occurrence) -> Resolved {
        if let mapped = Meetings.mappedProfile(calendar: occurrence.calendar,
                                               account: occurrence.account,
                                               mappings: config.meetingsCalendars),
            let profile = config.browserProfiles[mapped.profile]
        {
            return Resolved(profile: profile, profileLabel: profile.display,
                            deciderLabel: "calendar")
        }
        if let resolved = resolveWeb?(occurrence.link.url) {
            return Resolved(profile: resolved.profile,
                            profileLabel: resolved.profile.display,
                            deciderLabel: resolved.label)
        }
        return Resolved(profile: nil, profileLabel: "browser", deciderLabel: "default")
    }

    func join() -> Bool {
        guard chipVisible, let candidate = current else { return false }
        let occurrence = candidate.occurrence
        let resolved = resolve(occurrence)
        spend(occurrence, action: "joined",
              decider: resolved.deciderLabel,
              lead: Moment.now.date.timeIntervalSince(occurrence.start))
        if let native = Meetings.nativeJoin(for: occurrence.link),
           let appURL = native.bundleIDs.lazy.compactMap({
               NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
           }).first,
           let url = URL(string: native.url)
        {
            Log.info("meeting", ["join": occurrence.link.provider.rawValue, "via": "app"])
            SystemEvents.open([url], withApplicationAt: appURL,
                              configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        Log.info("meeting", ["join": occurrence.link.provider.rawValue,
                             "via": "browser", "decider": resolved.deciderLabel])
        if let profile = resolved.profile {
            openWeb?(occurrence.link.url, profile)
        } else if let url = URL(string: occurrence.link.url) {
            SystemEvents.open(url)
        }
        return true
    }

    func dismiss() -> Bool {
        guard chipVisible, let candidate = current else { return false }
        spend(candidate.occurrence, action: "dismissed",
              decider: resolve(candidate.occurrence).deciderLabel, lead: nil)
        return true
    }

    private func spend(_ occurrence: Meetings.Occurrence, action: String,
                       decider: String, lead: Double?)
    {
        var spent = loadSpent()
        spent.insert(occurrence.key)
        saveSpent(Meetings.prune(spent: spent, keeping: occurrences))
        observations?.meetingChip(action: action,
                                  provider: occurrence.link.provider.rawValue,
                                  decider: decider, lead: lead)
        hideChip()
        current = nil
        evaluate()
    }

    private var chipContent: NSView?

    static let chipHeight = BarTheme.rowHeight
    static let stubWidth: CGFloat = {
        var widest: CGFloat = 0
        for night in [false, true] {
            func figure(_ text: String) -> CGFloat {
                BarTheme.width(of: text, in: .figure, tabular: true, night: night)
            }
            func unit(_ text: String) -> CGFloat {
                BarTheme.width(of: text, in: .key, night: night)
            }
            let legends: [CGFloat] = [
                max(figure("88"), unit("MIN")),
                max(figure("88"), unit("SEC")),
                BarTheme.width(of: "Now", in: .emphasis, night: night),
                max(figure("88"), unit("MIN AGO")),
            ]
            widest = max(widest, legends.max() ?? 0)
        }
        return widest + Grid.close * 2
    }()

    private static let bodyWidth: CGFloat = 184

    static func stub(for phase: Meetings.Phase) -> (number: String, unit: String?, lit: Bool, quiet: Bool) {
        switch phase {
        case let .upcoming(minutes): ("\(minutes)", "min", false, false)
        case let .soon(seconds): ("\(seconds)", "sec", true, false)
        case .now: ("Now", nil, true, false)
        case let .inProgress(minutes): ("\(minutes)", "min ago", false, true)
        }
    }

    static func meta(place: String, people: Int?) -> String {
        guard let people, people > 1 else { return place }
        return "\(place) · \(people) people"
    }

    private struct Face: Equatable {
        let key: String
        let title: String
        let meta: String
        let unit: String?
        let lit: Bool
        let quiet: Bool
    }

    private var face: Face?
    private weak var countField: NSTextField?

    private func render(_ candidate: Meetings.Candidate) {
        let occurrence = candidate.occurrence
        let resolved = resolve(occurrence)
        let native = Meetings.nativeJoin(for: occurrence.link) != nil ? Self.providerName(occurrence.link.provider) : nil
        let place = native ?? (resolved.profile == nil ? "Browser" : resolved.profileLabel)
        let meta = Self.meta(place: place, people: occurrence.people)
        let stub = Self.stub(for: candidate.phase)
        let drawn = Face(key: occurrence.key, title: occurrence.title, meta: meta,
                         unit: stub.unit, lit: stub.lit, quiet: stub.quiet)
        if panel.isVisible, drawn == face, let countField {
            countField.stringValue = stub.number
            root.setAccessibilityLabel(Self.sentence(title: occurrence.title, phase: candidate.phase) + ", " + meta)
            return
        }
        chipContent?.removeFromSuperview()
        (root.subviews.first { $0 is PaneEdge } as? PaneEdge)?.litShape = nil

        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        chipContent = content

        let stubView = StubFace(lit: stub.lit)
        stubView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stubView)
        let edge = root.subviews.first { $0 is PaneEdge } as? PaneEdge
        stubView.onShape = { [weak edge] stub, path in
            guard let edge else { return }
            var move = CGAffineTransform(translationX: edge.convert(NSPoint.zero, from: stub).x,
                                         y: edge.convert(NSPoint.zero, from: stub).y)
            edge.litShape = stub.lit ? path.copy(using: &move) : nil
        }
        let ink: NSColor = stub.lit ? BarTheme.onAccent : (stub.quiet ? recess.quietInk : recess.ink)
        let number = NSTextField(labelWithString: stub.number)
        number.setRole(stub.unit == nil ? .emphasis : .figure)
        number.textColor = ink
        number.alignment = .center
        let unitField = NSTextField(labelWithString: "")
        if let unit = stub.unit {
            let attributes = BarTheme.attributes(
                .key, color: stub.lit ? BarTheme.onAccent.withAlphaComponent(0.8) : recess.quietInk,
            )
            unitField.attributedStringValue = NSAttributedString(string: unit.uppercased(), attributes: attributes)
            unitField.followLook()
        }
        unitField.alignment = .center
        let count = NSStackView(views: stub.unit == nil ? [number] : [number, unitField])
        count.orientation = .vertical
        count.alignment = .centerX
        count.spacing = Grid.hair
        count.translatesAutoresizingMaskIntoConstraints = false
        stubView.addSubview(count)

        let perforation = PerforationView()
        perforation.translatesAutoresizingMaskIntoConstraints = false
        perforation.ink = stub.lit ? BarTheme.onAccent.withAlphaComponent(0.3) : BarTheme.hairline
        content.addSubview(perforation)

        let title = NSTextField(labelWithString: occurrence.title)
        title.setRole(.quietVoice)
        title.textColor = recess.ink
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let detail = NSTextField(labelWithString: meta)
        detail.setRole(.meta)
        detail.textColor = recess.quietInk
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let body = NSStackView(views: [title, detail])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = Grid.hair
        body.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(body)

        let strokes = Keycaps.strokes(["lode"], double: true, lit: !stub.quiet)
        if stub.quiet {
            strokes.recede(ink: recess.ink, quietInk: recess.quietInk)
        }
        let join = Keycaps.CapGroup(strokes: strokes,
                                    action: { [weak self] in _ = self?.join() })
        join.translatesAutoresizingMaskIntoConstraints = false
        join.setAccessibilityLabel("Join")
        content.addSubview(join)

        let close = ChipClose(recess: recess) { [weak self] in _ = self?.dismiss() }
        close.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(close)

        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.heightAnchor.constraint(equalToConstant: Self.chipHeight),
            stubView.topAnchor.constraint(equalTo: content.topAnchor),
            stubView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stubView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stubView.widthAnchor.constraint(equalToConstant: Self.stubWidth),
            count.centerXAnchor.constraint(equalTo: stubView.centerXAnchor),
            count.centerYAnchor.constraint(equalTo: stubView.centerYAnchor),
            perforation.leadingAnchor.constraint(equalTo: stubView.trailingAnchor, constant: -1),
            perforation.widthAnchor.constraint(equalToConstant: Grid.hair),
            perforation.topAnchor.constraint(equalTo: content.topAnchor),
            perforation.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: stubView.trailingAnchor, constant: Grid.part),
            body.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            body.widthAnchor.constraint(lessThanOrEqualToConstant: Self.bodyWidth),
            join.leadingAnchor.constraint(equalTo: body.trailingAnchor, constant: Grid.part),
            close.leadingAnchor.constraint(equalTo: join.trailingAnchor, constant: Grid.close),
            close.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            close.topAnchor.constraint(equalTo: content.topAnchor),
            close.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            close.widthAnchor.constraint(equalToConstant: ChipClose.width),
            join.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(Self.sentence(title: occurrence.title, phase: candidate.phase) + ", " + meta)

        root.layoutSubtreeIfNeeded()
        let size = NSSize(width: root.fittingSize.width.rounded(.up), height: Self.chipHeight)
        let wasVisible = panel.isVisible
        Movable.place(panel, size: size) {
            let visible = ActivePolicy.presentationFrame
            return NSPoint(x: (visible.maxX - size.width - Grid.section).rounded(),
                           y: (visible.maxY - size.height - Grid.section).rounded())
        }
        panel.orderFrontRegardless()
        starNote?.surfaceShown(panel, fresh: !wasVisible)
        if !wasVisible {
            onChipShown()
        }
        let fresh = !wasVisible || shown?.key != occurrence.key
        if stub.quiet {
            if fresh || shown?.quiet != true {
                recess.recedeAtOnce()
            }
        } else if fresh || shown?.lit != stub.lit || shown?.quiet == true {
            recess.touch()
        }
        shown = (occurrence.key, stub.lit, stub.quiet)
        face = drawn
        countField = number
    }

    #if DEBUG
        var chipWords: [String] {
            func words(_ view: NSView) -> [String] {
                view.subviews.flatMap { sub -> [String] in
                    if let field = sub as? NSTextField, !field.stringValue.isEmpty {
                        return [field.stringValue]
                    }
                    return words(sub)
                }
            }
            return chipContent.map(words) ?? []
        }

        var stubLit: Bool {
            chipLit
        }

        var chipSize: NSSize {
            panel.frame.size
        }

        var chipRoot: NSView {
            root
        }
    #endif

    private func showPrime() {
        for view in primeRoot.subviews where view is NSStackView {
            view.removeFromSuperview()
        }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Grid.close
        stack.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "Meetings")
        title.setRole(.roomTitle)
        title.textColor = BarTheme.ink
        stack.addArrangedSubview(title)
        let body = NSTextField(wrappingLabelWithString:
            "Lodestar can offer your next meeting a few minutes before it "
                + "starts. Tap star twice and you are in it, in the right app "
                + "or browser profile.\n\nmacOS asks you to allow calendar "
                + "access first. Nothing about your events leaves your Mac.")
        body.setRole(.voice)
        body.textColor = BarTheme.secondaryColor
        body.alignment = .natural
        body.isSelectable = false
        body.preferredMaxLayoutWidth = Self.primeText
        body.widthAnchor.constraint(lessThanOrEqualToConstant: Self.primeText).isActive = true
        stack.addArrangedSubview(body)
        stack.setCustomSpacing(Grid.group, after: body)

        let footer = NSStackView()
        footer.orientation = .horizontal
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(spacer)
        footer.addArrangedSubview(Keycaps.line([
            .init(["esc"], "Not now", action: { [weak self] in self?.notNowPressed() }),
            .init(["⏎"], "Allow calendar access", action: { [weak self] in self?.allowPressed() }, lit: true),
        ]))
        footer.widthAnchor.constraint(equalToConstant: Self.primeText).isActive = true
        stack.addArrangedSubview(footer)

        primeRoot.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: primeRoot.topAnchor, constant: Grid.margin),
            stack.leadingAnchor.constraint(equalTo: primeRoot.leadingAnchor, constant: Grid.margin),
            stack.trailingAnchor.constraint(equalTo: primeRoot.trailingAnchor, constant: -Grid.margin),
        ])
        primeRoot.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.primeWidth,
                          height: stack.fittingSize.height + Grid.margin * 2)
        Movable.place(prime, size: size) {
            let visible = ActivePolicy.presentationFrame
            return NSPoint(x: visible.midX - size.width / 2,
                           y: visible.midY - size.height / 2 + Grid.margin)
        }
        prime.makeKeyAndOrderFront(nil)
    }

    private func allowPressed() {
        prime.orderOut(nil)
        let handle: (Bool) -> Void = { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                Log.info("meetings", ["calendar-access": granted ? "granted" : "denied"])
                self.reconcile()
            }
        }
        if #available(macOS 14.0, *) {
            store.requestFullAccessToEvents { granted, _ in handle(granted) }
        } else {
            store.requestAccess(to: .event) { granted, _ in handle(granted) }
        }
    }

    private func notNowPressed() {
        prime.orderOut(nil)
        _ = setEnabled?(false)
    }

    #if DEBUG
        static func preview(_ index: Int, startingIn offset: TimeInterval = 4 * 60,
                            title: String = "Product sync") -> MeetingController
        {
            let controller = MeetingController()
            DispatchQueue.main.async {
                if index == 0 {
                    controller.stage(title: title, startingIn: offset)
                    let frame = controller.panel.frame
                    let content = controller.panel.contentView
                    controller.panel.orderOut(nil)
                    let host = KeyablePanel(
                        contentRect: frame,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false,
                    )
                    host.level = .floating
                    host.isOpaque = false
                    host.backgroundColor = .clear
                    host.hasShadow = false
                    host.isReleasedWhenClosed = false
                    host.contentView = content
                    host.setFrame(frame, display: true)
                    host.makeKeyAndOrderFront(nil)
                    host.orderFrontRegardless()
                    previewHost = host
                } else {
                    controller.showPrime()
                }
            }
            return controller
        }

        private func stage(title: String, startingIn offset: TimeInterval) {
            let start = Moment.now.date.addingTimeInterval(offset)
            let occurrence = Meetings.Occurrence(
                eventID: "preview", title: title,
                start: start, end: start.addingTimeInterval(30 * 60),
                link: Meetings.Link(provider: .zoom,
                                    url: "https://zoom.us/j/123456789"),
                calendar: "Work", account: "Google", people: 6,
            )
            occurrences = [occurrence]
            evaluate()
        }

        var chipWindow: NSWindow {
            panel
        }

        static func staged(title: String = "Product sync", startingIn offset: TimeInterval,
                           starNote: StarNote? = nil) -> MeetingController
        {
            let controller = MeetingController()
            controller.starNote = starNote
            controller.stage(title: title, startingIn: offset)
            return controller
        }

        func unstage() {
            hideChip()
            current = nil
        }

        func refreshForTesting() {
            refresh()
        }

        func stopForTesting() {
            stop()
        }

        private static var previewHost: NSPanel?
    #endif
}

extension MeetingController {
    static func sentence(title: String, phase: Meetings.Phase) -> String {
        switch phase {
        case let .upcoming(minutes):
            "\(title) begins in \(spelled(minutes)) minute\(minutes == 1 ? "" : "s")"
        case let .soon(seconds):
            "\(title) begins in \(seconds) second\(seconds == 1 ? "" : "s")"
        case .now:
            "\(title) is beginning"
        case let .inProgress(minutes):
            "\(title) started \(spelled(minutes)) minute\(minutes == 1 ? "" : "s") ago"
        }
    }

    static func spelled(_ n: Int) -> String {
        let words = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
                     "ten", "eleven", "twelve"]
        return n >= 0 && n < words.count ? words[n] : String(n)
    }

    static func whereItOpens(native: String?, profile: String?, calendar: String?) -> String {
        let place = "In " + (native ?? profile ?? "your browser")
        return calendar.map { "\(place), from the \($0) calendar" } ?? place
    }

    static func providerName(_ provider: Meetings.Provider) -> String {
        switch provider {
        case .zoom: "Zoom"
        case .meet: "Google Meet"
        case .teams: "Teams"
        case .webex: "Webex"
        case .facetime: "FaceTime"
        }
    }
}

final class StubFace: NSView {
    let lit: Bool
    var onShape: ((StubFace, CGPath) -> Void)? {
        didSet {
            if let path = shape {
                onShape?(self, path)
            }
        }
    }

    private var shape: CGPath?

    init(lit: Bool) {
        self.lit = lit
        super.init(frame: .zero)
    }

    required init?(coder _: NSCoder) {
        nil
    }

    static func path(in rect: CGRect, radius: CGFloat) -> CGPath {
        let r = min(radius, rect.height / 2)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX, y: rect.minY + r), radius: r)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX + r, y: rect.maxY), radius: r)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }

    override func layout() {
        super.layout()
        let path = Self.path(in: bounds, radius: BarTheme.surfaceRadius)
        shape = path
        onShape?(self, path)
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        guard lit, let shape else { return }
        BarTheme.accent.setFill()
        NSBezierPath(cgPath: shape).fill()
    }
}

final class ChipClose: NSView {
    static let diameter = MeetingController.chipHeight - Grid.close * 2
    static let width = diameter + Grid.close

    private let recess: Recess
    private let action: () -> Void
    private var hovering = false {
        didSet { needsDisplay = true }
    }

    private var pressing = false {
        didSet { needsDisplay = true }
    }

    init(recess: Recess, action: @escaping () -> Void) {
        self.recess = recess
        self.action = action
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Skip")
    }

    required init?(coder _: NSCoder) {
        nil
    }

    var circle: NSRect {
        NSRect(x: 0, y: (bounds.midY - Self.diameter / 2).rounded(), width: Self.diameter, height: Self.diameter)
    }

    var state: Keycaps.CapState {
        pressing ? .pressed : (hovering ? .hovered : .resting)
    }

    var markInk: NSColor {
        state == .resting ? recess.quietInk : recess.ink
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(rect: circle, options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways],
                                       owner: self))
    }

    override func mouseEntered(with _: NSEvent) {
        hovering = true
    }

    override func mouseExited(with _: NSEvent) {
        hovering = false
        pressing = false
    }

    override func cursorUpdate(with _: NSEvent) {
        NSCursor.pointingHand.set()
    }

    override func mouseDown(with _: NSEvent) {
        pressing = true
    }

    override func mouseUp(with event: NSEvent) {
        let inside = circle.contains(convert(event.locationInWindow, from: nil))
        pressing = false
        if inside {
            action()
        }
    }

    override func draw(_: NSRect) {
        let circle = circle
        recess.ink.withAlphaComponent(state.fill).setFill()
        NSBezierPath(ovalIn: circle).fill()
        let arm = Self.diameter * 0.14
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: circle.midX - arm, y: circle.midY - arm))
        cross.line(to: NSPoint(x: circle.midX + arm, y: circle.midY + arm))
        cross.move(to: NSPoint(x: circle.midX - arm, y: circle.midY + arm))
        cross.line(to: NSPoint(x: circle.midX + arm, y: circle.midY - arm))
        cross.lineWidth = 1.75
        cross.lineCapStyle = .round
        markInk.setStroke()
        cross.stroke()
    }
}

final class PerforationView: NSView {
    var ink: NSColor = BarTheme.hairline {
        didSet { needsDisplay = true }
    }

    override func draw(_: NSRect) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: bounds.midX, y: bounds.minY + Grid.tight))
        path.line(to: NSPoint(x: bounds.midX, y: bounds.maxY - Grid.tight))
        path.lineWidth = 1.5
        path.setLineDash([3, 3], count: 2, phase: 0)
        ink.setStroke()
        path.stroke()
    }
}
