import AppKit
import CoreGraphics

/// Per-display layouts: every monitor owns an ordered set of equal-sized
/// windows, and verbs act on the active display — the one under
/// the pointer (ActivePolicy). Resting posture is one window,
/// full-screen, per display; multiplicity only ever comes from an explicit
/// beside-summon or a breath.
public final class LayoutController {
    /// Nine, because the digits are the addresses: `lode 1…9` reaches
    /// every member, and a tenth window made 9 ambiguous (the "last" it
    /// promised was a window no digit could name). Beyond this is not
    /// usefully navigable, so the tenth beside-summon is refused rather
    /// than supported.
    public static let maxWindows = 9

    public struct DisplayLayout: Equatable {
        public var members: [CGWindowID] = []
        public var orientation: Orientation = .horizontal
    }

    struct Snapshot: Equatable {
        let display: CGDirectDisplayID
        let layout: DisplayLayout
    }

    /// One gesture on the timeline: the displays it touched, plus the
    /// windows it swept. The sweep rides the same step as the summon that
    /// caused it, so one `lode ←` restores the whole stage — a gesture
    /// with a half-reversible door would be the first in the app.
    struct Step: Equatable {
        var snapshots: [Snapshot]
        /// Parked when this step is applied — the redo of a sweep.
        var park: [CGWindowID] = []
        /// Unparked when this step is applied — the undo of one.
        var unpark: [CGWindowID] = []
    }

    /// A departed monitor's arrangement, keyed by hardware UUID, waiting
    /// for the monitor to return. In-memory only — a restart while
    /// undocked forgets it, deliberately (restarts are fresh).
    public struct DormantLayout: Equatable {
        public let members: [CGWindowID]
        public let orientation: Orientation
    }

    private var layouts: [CGDirectDisplayID: DisplayLayout] = [:]
    /// One gesture, one entry: a step is every display the gesture
    /// touched, snapshotted together — a cross-display move holds both
    /// its source and its destination, so one undo restores both.
    private var undoStack: [Step] = [] { didSet { undoEdits &+= 1 } }
    private var redoStack: [Step] = []
    /// Counts every change to the undo stack, a push, a fold, a pop, a
    /// drop or an old step aged out, so a step is known by the count it
    /// was left at and never by the stack's depth, which stays the same
    /// at the cap while the top changes.
    private var undoEdits = 0
    /// Set while one placement runs, with the chord phrase its summon
    /// belongs to, if any. Nothing outside a placement joins or starts a
    /// phrase.
    private var placing = false
    private var placingPhrase: LodePhase.Phrase?
    /// The phrase whose own step is on top, and the count the stack stood
    /// at when that step was last recorded or folded into. A letter joining
    /// that same phrase folds into the top step only while the stack still
    /// stands at this count: the phrase's step is on top and nothing, undo
    /// and other gestures included, has touched the stack since. Otherwise
    /// the letter records a step of its own, which becomes the phrase's. A
    /// letter of another phrase never folds, however soon it lands.
    private var phraseStep: (id: Int, edits: Int)?
    private var retileGenerations: [CGDirectDisplayID: Int] = [:]
    private var dormant: [String: DormantLayout] = [:]
    private var knownUUIDs: [CGDirectDisplayID: String] = [:]
    /// The usable area each laid-out display had when it was last tiled.
    /// Reconciliation used to branch on display *identity* alone, so a
    /// display that stayed put but changed shape — a resolution switch, an
    /// arrangement drag, the Dock appearing — kept a tiling cut for the
    /// old rectangle: overlaps, gaps, or a strip hidden under the Dock,
    /// until some other layout verb happened to re-cut it.
    private var tiledFrames: [CGDirectDisplayID: CGRect] = [:]
    /// Where each member stood when its display's last retile came to
    /// rest, read back from the window rather than asked for, so a window
    /// that took less than its slice is recorded where it settled. A
    /// member has no entry while its display is being retiled, and keeps
    /// the entry after a drag: comparing the two is how the focus outline
    /// knows a window is no longer where Lodestar put it.
    private var placed: [CGWindowID: CGRect] = [:]

    private let model: WindowQuerying
    private let parking: ParkingLot
    private let mover: WindowMoving
    private let displays: DisplayOracle
    /// Where the AX moves run. Nil executes them inline — tests, and any
    /// caller that needs the world settled on return. The app passes a
    /// serial queue: a retile is ten AX round trips per member, each one
    /// bounded only by the target app's event loop, and the tap shares
    /// the main run loop — so a wedged app used to hold the machine's
    /// keyboard for as long as its slowest window took to answer.
    private let moveQueue: DispatchQueue?

    public var onChange: (() -> Void)?
    /// A retile came to rest: every member of the display is where this
    /// controller left it, and `placedFrame(of:)` says where that is.
    public var onPlaced: ((CGDirectDisplayID) -> Void)?
    /// One retile batch finished: its wall-clock seconds and member count
    /// — the instrument observing itself.
    public var onMoves: ((TimeInterval, Int) -> Void)?

    public init(model: WindowQuerying, parking: ParkingLot,
                mover: WindowMoving = AXMover(), displays: DisplayOracle = .live,
                moveQueue: DispatchQueue? = nil) {
        self.model = model
        self.parking = parking
        self.mover = mover
        self.displays = displays
        self.moveQueue = moveQueue
    }

    // MARK: - Active display

    /// The monitor being used: the one under the pointer, else the one
    /// holding the focused window, else the first.
    public func activeDisplay() -> Displays.DisplayInfo? {
        if let location = CGEvent(source: nil)?.location,
           let display = displays.displayContaining(CGRect(origin: location, size: CGSize(width: 1, height: 1))) {
            return display
        }
        if let focused = model.focusedWindow, focused.isAlive,
           let display = displays.displayContaining(focused.frame) {
            return display
        }
        return displays.ordered().first
    }

    public func members(on display: CGDirectDisplayID) -> [CGWindowID] {
        layouts[display]?.members ?? []
    }

    public func orientation(on display: CGDirectDisplayID) -> Orientation {
        (layouts[display] ?? fresh(display)).orientation
    }

    /// A display's first layout, divided along its long side.
    private func fresh(_ display: CGDirectDisplayID) -> DisplayLayout {
        guard let bounds = displays.ordered().first(where: { $0.id == display })?.bounds else {
            return DisplayLayout()
        }
        return DisplayLayout(orientation: .natural(for: bounds))
    }

    /// Set a display's orientation without touching membership — a breath
    /// resurrecting onto an empty display carries its saved orientation.
    public func setOrientation(_ orientation: Orientation, on display: CGDirectDisplayID) {
        var layout = layouts[display] ?? fresh(display)
        guard layout.orientation != orientation else { return }
        layout.orientation = orientation
        layouts[display] = layout
        retile(on: display)
    }

    /// Every window in any display's layout — the visible world.
    public var allMembers: Set<CGWindowID> {
        Set(layouts.values.flatMap(\.members))
    }

    /// The frame a member was left in by the last retile that came to
    /// rest; nil while one is in flight, and for a window in no layout.
    public func placedFrame(of id: CGWindowID) -> CGRect? { placed[id] }

    public func display(of windowID: CGWindowID) -> CGDirectDisplayID? {
        layouts.first { $0.value.members.contains(windowID) }?.key
    }

    // MARK: - Mutations (display-scoped)

    /// Plain summon: this window becomes the display's whole layout,
    /// full-screen. The display's previous members are parked, and so is
    /// anything in `sweeping` — the session-claimed strays the summon
    /// takes with it. The sweep rides this gesture's own undo step, so
    /// one undo restores members and swept alike.
    public func replace(with id: CGWindowID, on display: CGDirectDisplayID,
                        sweeping: [CGWindowID] = []) {
        recordUndo(touching: id, on: display, unparking: sweeping)
        detach(id)
        var layout = layouts[display] ?? fresh(display)
        let previous = layout.members.filter { $0 != id }
        layout.members = [id]
        layouts[display] = layout
        parking.claim(id)
        park(previous)
        park(sweeping.filter { $0 != id })
        retile(on: display)
        onChange?()
    }

    /// Beside-summon: join the display's layout as an equal member.
    /// Returns false — having touched nothing — when the display is at
    /// its cap: the tenth window is prevented, not absorbed. Replacing
    /// instead, which is what this used to do, answered "beside" with a
    /// takeover — the one summon whose meaning must never drift.
    @discardableResult
    public func add(_ id: CGWindowID, on display: CGDirectDisplayID) -> Bool {
        var layout = layouts[display] ?? fresh(display)
        if layout.members.contains(id) {
            parking.claim(id)
            retile(on: display)
            return true
        }
        guard layout.members.count < Self.maxWindows else {
            Log.info("layout", ["display": display, "note": "at cap, refused"])
            return false
        }
        parking.claim(id)
        recordUndo(touching: id, on: display)
        detach(id)
        layout = layouts[display] ?? fresh(display)
        layout.members.append(id)
        layouts[display] = layout
        retile(on: display)
        onChange?()
        return true
    }

    /// A window died or left; its display's survivors retile. World-driven,
    /// so not an undo step.
    public func remove(_ id: CGWindowID) {
        guard let display = display(of: id) else { return }
        layouts[display]?.members.removeAll { $0 == id }
        retile(on: display)
        onChange?()
    }

    public func flipOrientation(on display: CGDirectDisplayID) {
        recordUndo(display)
        var layout = layouts[display] ?? fresh(display)
        layout.orientation = layout.orientation.flipped
        layouts[display] = layout
        retile(on: display)
        onChange?()
    }

    /// Restore a breath: the whole world at once, one group per display —
    /// and one undo step for all of it. Every display the restore touches
    /// is snapshotted together, including displays that only *lose* a
    /// member to it, so a single undo puts the whole world back.
    public func adoptGroups(_ groups: [CGDirectDisplayID: [CGWindowID]],
                            orientations: [CGDirectDisplayID: Orientation]) {
        let touched = Set(groups.keys)
            .union(groups.values.flatMap { $0 }.compactMap(display(of:)))
        recordUndo(touched.sorted())
        for (display, members) in groups {
            for id in members { detach(id) }
            var layout = layouts[display] ?? fresh(display)
            let incoming = Set(members)
            let previous = layout.members.filter { !incoming.contains($0) }
            layout.members = members
            if let orientation = orientations[display] { layout.orientation = orientation }
            layouts[display] = layout
            for id in members { parking.claim(id) }
            park(previous)
            retile(on: display)
        }
        onChange?()
    }

    // MARK: - Identity

    /// A display's hardware UUID, which outlives its id across reconnects.
    public func uuid(of display: CGDirectDisplayID) -> String? {
        knownUUIDs[display] ?? displays.uuid(display)
    }

    /// Where a breath's member goes home: the monitor it stood on, found
    /// by identity wherever it now stands in the arrangement. Nil when
    /// that monitor is not attached: its old frame would name whichever
    /// display now stands where it stood, a guess, and the caller's active
    /// display is the honest one. A breath saved before 0.55 knows only
    /// frames, so its members go by the display the frame falls on.
    public func home(for member: BreathMember) -> CGDirectDisplayID? {
        guard let uuid = member.display else { return displays.displayContaining(member.frame)?.id }
        return displays.ordered().first { self.uuid(of: $0.id) == uuid }?.id
    }

    // MARK: - Docking

    /// Reconcile the layout world with the monitors actually present.
    /// A departed display's members park and its arrangement is remembered
    /// by hardware UUID; the same monitor returning restores whatever the
    /// user hasn't re-placed since — the world-moved-on guard, same as
    /// the docking restore.
    public func reconcileDisplays() {
        let live = displays.ordered()
        let liveIDs = Set(live.map(\.id))

        for (display, layout) in layouts where !liveIDs.contains(display) {
            if let uuid = knownUUIDs[display], !layout.members.isEmpty {
                dormant[uuid] = DormantLayout(members: layout.members,
                                              orientation: layout.orientation)
            }
            park(layout.members)
            layouts.removeValue(forKey: display)
            retileGenerations.removeValue(forKey: display)
            knownUUIDs.removeValue(forKey: display)
            // The layout is gone, so its history has to go with it.
            // Undoing onto a departed display restored the snapshot,
            // claimed each window's parking spot — erasing the record that
            // it was parked — and then moved nothing, because retile
            // returns early for a display that is not there. The windows
            // stayed in the 1px sliver with nothing left that knew where
            // they had come from.
            undoStack.removeAll { step in step.snapshots.contains { $0.display == display } }
            redoStack.removeAll { step in step.snapshots.contains { $0.display == display } }
            Log.info("display-departed", ["display": display, "parked": layout.members.count])
            onChange?()
        }

        // Learn identities while the hardware is present — a UUID can only
        // be read from a connected display.
        for info in live where knownUUIDs[info.id] == nil {
            knownUUIDs[info.id] = displays.uuid(info.id)
        }

        for info in live {
            guard let uuid = knownUUIDs[info.id], let record = dormant[uuid] else { continue }
            dormant.removeValue(forKey: uuid) // one attempt per return
            guard (layouts[info.id]?.members ?? []).isEmpty else { continue }
            let placed = allMembers
            let restorable = record.members.filter { id in
                model.window(id)?.isAlive == true && !placed.contains(id)
            }
            guard !restorable.isEmpty else { continue }
            recordUndo(info.id)
            for id in restorable { parking.claim(id) }
            layouts[info.id] = DisplayLayout(members: restorable, orientation: record.orientation)
            retile(on: info.id)
            Log.info("display-returned", ["display": info.id, "restored": restorable.count])
            onChange?()
        }

        // A display that stayed but changed shape gets its cut redone.
        for info in live {
            guard var layout = layouts[info.id], !layout.members.isEmpty else { continue }
            let bounds = displays.visibleFrame(info.bounds)
            guard let tiled = tiledFrames[info.id], tiled != bounds else { continue }
            // A display turned on its side keeps dividing along its long
            // side, unless a hand had already chosen the other way.
            let was = Orientation.natural(for: tiled), now = Orientation.natural(for: bounds)
            if was != now, layout.orientation == was {
                layout.orientation = now
                layouts[info.id] = layout
            }
            Log.info("display-reshaped", ["display": info.id, "members": layout.members.count,
                                          "orientation": layout.orientation.rawValue])
            retile(on: info.id)
            onChange?()
        }
        // Nothing laid out on a display any more: forget its shape too.
        tiledFrames = tiledFrames.filter { liveIDs.contains($0.key) }
    }

    // MARK: - Undo / redo (one global timeline)

    /// Returns the affected display so focus can follow.
    @discardableResult
    public func undo() -> CGDirectDisplayID? {
        guard let step = undoStack.popLast() else { return nil }
        // The inverse step: today's world, and the sweep turned around —
        // what undoing brings back, redoing parks again.
        redoStack.append(Step(snapshots: step.snapshots.map { current($0.display) },
                              park: step.unpark, unpark: step.park))
        apply(step: step)
        // The last snapshot is the source in a cross-display step — where
        // the moved window just returned, which is where the eye went.
        return step.snapshots.last?.display
    }

    @discardableResult
    public func redo() -> CGDirectDisplayID? {
        guard let step = redoStack.popLast() else { return nil }
        undoStack.append(Step(snapshots: step.snapshots.map { current($0.display) },
                              park: step.unpark, unpark: step.park))
        apply(step: step)
        return step.snapshots.last?.display
    }

    /// Every display in the step restores under one rule: a window that
    /// belongs anywhere in the step is never parked by another display's
    /// half of it — parked-then-claimed was a visible flick to the sliver
    /// and back. The swept lists settle after the layouts: they touch
    /// only non-members, so the order is for reading, not correctness.
    private func apply(step: Step) {
        let arriving = Set(step.snapshots.flatMap(\.layout.members))
        for snapshot in step.snapshots { apply(snapshot, keeping: arriving) }
        for id in step.unpark {
            guard let window = model.window(id), window.isAlive else { continue }
            parking.unpark(window)
        }
        park(step.park)
        if !step.park.isEmpty || !step.unpark.isEmpty { onChange?() }
    }

    private func current(_ display: CGDirectDisplayID) -> Snapshot {
        Snapshot(display: display, layout: layouts[display] ?? fresh(display))
    }

    /// One placement, as the hand made it: every step it records is made
    /// between this and `endPlacement`. A letter that joins a chord phrase
    /// rides the phrase's step, so one `lode ←` restores the whole stage
    /// the phrase changed; any other placement begins a phrase of its own.
    public func beginPlacement(phrase: LodePhase.Phrase?) {
        placing = true
        placingPhrase = phrase
        if !(phrase?.joins ?? false) { phraseStep = nil }
    }

    public func endPlacement() {
        placing = false
        placingPhrase = nil
    }

    private func recordUndo(_ display: CGDirectDisplayID) {
        recordUndo([display])
    }

    /// The undo for a summon: the destination, plus — when the window is
    /// leaving another display's layout — the source, so undo returns it
    /// home instead of parking it as a stranger. `unparking` is the
    /// sweep's half of the step: what one undo must bring back.
    private func recordUndo(touching id: CGWindowID, on display: CGDirectDisplayID,
                            unparking: [CGWindowID] = []) {
        var displays = [display]
        if let source = self.display(of: id), source != display {
            displays.append(source)
        }
        recordUndo(displays, unparking: unparking)
    }

    private func recordUndo(_ displays: [CGDirectDisplayID],
                            unparking: [CGWindowID] = []) {
        let step = Step(snapshots: displays.map(current), unpark: unparking)
        if let phrase = placingPhrase, phrase.joins, let mark = phraseStep,
           mark.id == phrase.id, mark.edits == undoEdits {
            // The phrase's own step already holds the stage as it stood
            // before the phrase; a display this letter touches that the
            // step did not is snapshotted now, which is still before it.
            var joined = undoStack.removeLast()
            for snapshot in step.snapshots
                where !joined.snapshots.contains(where: { $0.display == snapshot.display }) {
                joined.snapshots.append(snapshot)
            }
            joined.unpark += unparking
            undoStack.append(joined)
            phraseStep = (phrase.id, undoEdits)
            redoStack.removeAll()
            return
        }
        if undoStack.last == step { return }
        undoStack.append(step)
        if undoStack.count > 20 { undoStack.removeFirst() }
        redoStack.removeAll()
        if placing { phraseStep = placingPhrase.map { ($0.id, undoEdits) } }
    }

    private func apply(_ snapshot: Snapshot, keeping: Set<CGWindowID> = []) {
        let incoming = Set(snapshot.layout.members)
        let previous = (layouts[snapshot.display]?.members ?? [])
            .filter { !incoming.contains($0) && !keeping.contains($0) }
        Log.info("layout", [
            "display": snapshot.display,
            "was": layouts[snapshot.display]?.members ?? [],
            "now": snapshot.layout.members,
            "orientation": snapshot.layout.orientation.rawValue,
            "parking": previous,
        ])
        for id in snapshot.layout.members { detach(id) }
        layouts[snapshot.display] = snapshot.layout
        for id in snapshot.layout.members { parking.claim(id) }
        park(previous)
        retile(on: snapshot.display)
        onChange?()
    }

    // MARK: - Helpers

    /// A window belongs to at most one display's layout.
    private func detach(_ id: CGWindowID) {
        for (display, var layout) in layouts where layout.members.contains(id) {
            layout.members.removeAll { $0 == id }
            layouts[display] = layout
            retile(on: display)
        }
    }

    private func park(_ ids: [CGWindowID]) {
        for id in ids {
            if let window = model.window(id), window.isAlive {
                parking.park(window)
            }
        }
    }

    // MARK: - Tiling

    public func retile(on display: CGDirectDisplayID) {
        guard var layout = layouts[display] else { return }
        layout.members.removeAll { model.window($0)?.isAlive != true }
        layouts[display] = layout
        // Nothing on this display is placed until the moves have landed,
        // and a window that left every layout is placed nowhere.
        let everyMember = allMembers
        placed = placed.filter { everyMember.contains($0.key) && !layout.members.contains($0.key) }
        let generation = (retileGenerations[display] ?? 0) + 1
        retileGenerations[display] = generation
        guard !layout.members.isEmpty else { return }

        guard let displayBounds = displays.ordered().first(where: { $0.id == display })?.bounds else { return }
        let bounds = displays.visibleFrame(displayBounds)
        tiledFrames[display] = bounds
        let frames = Tiling.frames(count: layout.members.count, in: bounds, orientation: layout.orientation)

        // The decision happens here, on the model's thread; only the AX
        // conversation moves. Windows are captured now so the batch acts
        // on the members this retile decided, not on whatever the layout
        // holds by the time a queue gets to it.
        var moves: [(WindowModel.Window, CGRect)] = []
        for (id, frame) in zip(layout.members, frames) {
            guard let window = model.window(id), window.isAlive else { continue }
            moves.append((window, frame))
        }
        let members = layout.members
        let slices = moves.map { (id: $0.0.id, slice: $0.1) }
        perform(moves: moves) { [weak self] in
            guard let self, self.retileGenerations[display] == generation else { return }
            for id in members { self.model.refreshFrame(id) }
            self.settle(slices, on: display, generation: generation)
            let controller = MainQueueOnly(value: WeakRef(self))
            onMain(after: .milliseconds(150)) {
                controller.value.object?.correctivePass(on: display, generation: generation)
            }
        }
    }

    /// A member that could not fill its slice is centered in it. The
    /// frames were just read back, so this sees what each window actually
    /// took — System Settings clamps its width inside the size write, so
    /// the read that follows already says so — and the position writes
    /// ride the lane behind the moves. Runs again from the corrective
    /// pass, which is what catches a window that answered late, either
    /// way: one that shrank after the read is centered then, one that
    /// grew to its edge from a centered origin is put back at the edge.
    @discardableResult
    private func settle(_ slices: [(id: CGWindowID, slice: CGRect)],
                        on display: CGDirectDisplayID, generation: Int) -> Bool {
        var moves: [(WindowModel.Window, CGPoint)] = []
        for (id, slice) in slices {
            guard let window = model.window(id), window.isAlive,
                  let origin = Tiling.settledOrigin(of: window.frame, in: slice) else { continue }
            moves.append((window, origin))
        }
        guard !moves.isEmpty else { return false }
        let ids = moves.map { $0.0.id }
        Log.info("layout-centered", ["display": display, "windows": ids])
        perform(positions: moves) { [weak self] in
            guard let self, self.retileGenerations[display] == generation else { return }
            for id in ids { self.model.refreshFrame(id) }
            self.recordPlaced(on: display)
        }
        return true
    }

    /// The display's retile has come to rest: each member's frame, as the
    /// window reports it now, is where Lodestar put it.
    private func recordPlaced(on display: CGDirectDisplayID) {
        for id in layouts[display]?.members ?? [] {
            guard let window = model.window(id), window.isAlive else { continue }
            placed[id] = window.frame
        }
        onPlaced?(display)
    }

    /// Accessibility work that belongs in the move lane: run after every
    /// write queued ahead of it, on the lane's own thread — inline when
    /// there is no lane. A raise or an un-minimize made this way waits
    /// behind the moves it follows instead of blocking the keyboard.
    public func onMoveLane(_ work: @escaping @Sendable () -> Void) {
        guard let moveQueue else { return work() }
        moveQueue.async(execute: work)
    }

    /// Run a batch of frame writes, then `completion` on the main thread.
    /// Inline when no queue was given — the tests' world, where the moves
    /// must land before the assertion. Ordering across batches holds
    /// either way: the queue is serial.
    private func perform(moves: [(WindowModel.Window, CGRect)],
                         completion: @escaping () -> Void) {
        guard let moveQueue else {
            let began = ContinuousClock.now
            for (window, frame) in moves { mover.setFrame(window, frame) }
            onMoves?(began.secondsElapsed, moves.count)
            completion()
            return
        }
        // The two callbacks are the controller's, used on main only: they
        // cross to the lane and back inside a box that says so.
        let report = MainQueueOnly(value: onMoves)
        let done = MainQueueOnly(value: completion)
        moveQueue.async { [mover] in
            let began = ContinuousClock.now
            for (window, frame) in moves { mover.setFrame(window, frame) }
            let took = began.secondsElapsed
            DispatchQueue.main.async {
                report.value?(took, moves.count)
                done.value()
            }
        }
    }

    /// Position writes on the same lane, in the same order, as the frame
    /// writes they follow. Not reported to `onMoves`: a settle is the
    /// tail of a retile, not a retile, and the instrument times batches.
    private func perform(positions: [(WindowModel.Window, CGPoint)],
                         completion: @escaping () -> Void) {
        guard let moveQueue else {
            for (window, point) in positions { mover.setPosition(window, point) }
            completion()
            return
        }
        let done = MainQueueOnly(value: completion)
        moveQueue.async { [mover] in
            for (window, point) in positions { mover.setPosition(window, point) }
            DispatchQueue.main.async { done.value() }
        }
    }

    /// The pass a retile schedules a beat after its moves, callable at
    /// once: the tests' world has no run loop to wait on.
    func runCorrectivePass(on display: CGDirectDisplayID) {
        correctivePass(on: display, generation: retileGenerations[display] ?? 0)
    }

    private func correctivePass(on display: CGDirectDisplayID, generation: Int) {
        guard retileGenerations[display] == generation,
              let layout = layouts[display], !layout.members.isEmpty else { return }
        for id in layout.members { model.refreshFrame(id) }
        let alive = layout.members.compactMap { model.window($0) }.filter(\.isAlive)
        // A member died under the pass: its removal retiles again, and that
        // retile is the one that comes to rest.
        guard alive.count == layout.members.count else { return }

        guard let displayBounds = displays.ordered().first(where: { $0.id == display })?.bounds else {
            recordPlaced(on: display)
            return
        }
        let bounds = displays.visibleFrame(displayBounds)
        let horizontal = layout.orientation == .horizontal
        let requested = Tiling.frames(count: alive.count, in: bounds, orientation: layout.orientation)

        var spans: [CGFloat] = []
        var stubbornTotal: CGFloat = 0
        var flexibleCount = 0
        for (window, want) in zip(alive, requested) {
            let achieved = horizontal ? window.frame.width : window.frame.height
            let wanted = horizontal ? want.width : want.height
            if achieved > wanted + 6 {
                spans.append(achieved)
                stubbornTotal += achieved
            } else {
                spans.append(-1)
                flexibleCount += 1
            }
        }
        let total = horizontal ? bounds.width : bounds.height
        let flexibleSpan = flexibleCount > 0 ? (total - stubbornTotal) / CGFloat(flexibleCount) : 0
        guard flexibleCount > 0, flexibleCount < alive.count, flexibleSpan >= 120 else {
            // Nothing to absorb: the cut stands, and whatever answered
            // late is settled against it.
            if !settle(zip(alive, requested).map { (id: $0.id, slice: $1) },
                       on: display, generation: generation) {
                recordPlaced(on: display)
            }
            return
        }

        var cursor = horizontal ? bounds.minX : bounds.minY
        var moves: [(WindowModel.Window, CGRect)] = []
        for (index, window) in alive.enumerated() {
            let span = spans[index] > 0 ? spans[index] : flexibleSpan
            let frame = horizontal
                ? CGRect(x: cursor, y: bounds.minY, width: span, height: bounds.height)
                : CGRect(x: bounds.minX, y: cursor, width: bounds.width, height: span)
            moves.append((window, frame))
            cursor += span
        }
        let members = layout.members
        let corrected = moves.map { (id: $0.0.id, slice: $0.1) }
        perform(moves: moves) { [weak self] in
            guard let self, self.retileGenerations[display] == generation else { return }
            for id in members { self.model.refreshFrame(id) }
            if !self.settle(corrected, on: display, generation: generation) {
                self.recordPlaced(on: display)
            }
        }
        Log.info("layout-corrective", ["display": display, "absorbed": alive.count - flexibleCount])
    }

    /// lode ⇧digit: insert-and-shift reorder within a display's layout.
    @discardableResult
    public func move(_ id: CGWindowID, toDigit digit: Int, on display: CGDirectDisplayID) -> Bool {
        let ordered = orderedByPosition(on: display)
        guard let reordered = Placement.reorder(ordered, move: id, toDigit: digit) else {
            return false
        }
        recordUndo(display)
        var layout = layouts[display] ?? fresh(display)
        layout.members = reordered
        layouts[display] = layout
        Log.info("reorder", ["display": display, "order": reordered])
        retile(on: display)
        onChange?()
        return true
    }

    /// lode+digit on the active display: 1 = leftmost/topmost … 9 = last.
    public func windowID(atDigit digit: Int, on display: CGDirectDisplayID) -> CGWindowID? {
        let ordered = orderedByPosition(on: display)
        guard !ordered.isEmpty else { return nil }
        if digit == 9 { return ordered.last }
        guard digit >= 1 && digit <= ordered.count else { return nil }
        return ordered[digit - 1]
    }

    public func orderedByPosition(on display: CGDirectDisplayID) -> [CGWindowID] {
        let entries = (layouts[display]?.members ?? []).compactMap { id -> (id: CGWindowID, frame: CGRect)? in
            guard let window = model.window(id), window.isAlive else { return nil }
            return (id, window.frame)
        }
        return Tiling.indexOrder(entries, orientation: orientation(on: display))
    }

    /// All members everywhere, display by display left to right, position-
    /// ordered within each — the breath capture order.
    public func worldOrderedByPosition() -> [CGWindowID] {
        displays.ordered().flatMap { orderedByPosition(on: $0.id) }
    }
}
