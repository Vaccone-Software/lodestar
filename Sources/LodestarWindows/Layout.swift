import AppKit
import CoreGraphics
import LodestarConfig
import LodestarCore
import Synchronization

public final class LayoutController {
    public static let maxWindows = 9

    public struct DisplayLayout: Equatable {
        public var members: [CGWindowID] = []
        public var orientation: Orientation = .horizontal
    }

    struct Snapshot: Equatable {
        let display: CGDirectDisplayID
        let layout: DisplayLayout
    }

    struct Step: Equatable {
        var snapshots: [Snapshot]
        var park: [CGWindowID] = []
        var unpark: [CGWindowID] = []
    }

    public struct DormantLayout: Equatable {
        public let members: [CGWindowID]
        public let orientation: Orientation
    }

    private var layouts: [CGDirectDisplayID: DisplayLayout] = [:]
    private var undoStack: [Step] = [] {
        didSet { undoEdits &+= 1 }
    }

    private var redoStack: [Step] = []
    private var undoEdits = 0
    private var placing = false
    private var placingPhrase: LodePhase.Phrase?
    private var phraseStep: (id: Int, edits: Int)?
    private var retileGenerations: [CGDirectDisplayID: Int] = [:]
    private var dormant: [String: DormantLayout] = [:]
    private var knownUUIDs: [CGDirectDisplayID: String] = [:]
    private var tiledFrames: [CGDirectDisplayID: CGRect] = [:]
    private var placed: [CGWindowID: CGRect] = [:]

    private let model: WindowQuerying
    private let parking: ParkingLot
    private let mover: WindowMoving
    private let displays: DisplayOracle
    private let moveQueue: DispatchQueue?

    public var onChange: (() -> Void)?
    public var onPlaced: ((CGDirectDisplayID) -> Void)?
    public var onMoves: ((TimeInterval, Int) -> Void)?

    public init(model: WindowQuerying, parking: ParkingLot,
                mover: WindowMoving = AXMover(), displays: DisplayOracle = .live,
                moveQueue: DispatchQueue? = nil)
    {
        self.model = model
        self.parking = parking
        self.mover = mover
        self.displays = displays
        self.moveQueue = moveQueue
    }

    public func activeDisplay() -> Displays.DisplayInfo? {
        if let location = CGEvent(source: nil)?.location,
           let display = displays.displayContaining(CGRect(origin: location, size: CGSize(width: 1, height: 1)))
        {
            return display
        }
        if let focused = model.focusedWindow, focused.isAlive,
           let display = displays.displayContaining(focused.frame)
        {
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

    private func fresh(_ display: CGDirectDisplayID) -> DisplayLayout {
        guard let bounds = displays.ordered().first(where: { $0.id == display })?.bounds else {
            return DisplayLayout()
        }
        return DisplayLayout(orientation: .natural(for: bounds))
    }

    public func setOrientation(_ orientation: Orientation, on display: CGDirectDisplayID) {
        var layout = layouts[display] ?? fresh(display)
        guard layout.orientation != orientation else { return }
        layout.orientation = orientation
        layouts[display] = layout
        retile(on: display)
    }

    public var allMembers: Set<CGWindowID> {
        Set(layouts.values.flatMap(\.members))
    }

    public func placedFrame(of id: CGWindowID) -> CGRect? {
        placed[id]
    }

    public func display(of windowID: CGWindowID) -> CGDirectDisplayID? {
        layouts.first { $0.value.members.contains(windowID) }?.key
    }

    public func replace(with id: CGWindowID, on display: CGDirectDisplayID,
                        sweeping: [CGWindowID] = [])
    {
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

    public func adoptGroups(_ groups: [CGDirectDisplayID: [CGWindowID]],
                            orientations: [CGDirectDisplayID: Orientation])
    {
        let touched = Set(groups.keys)
            .union(groups.values.flatMap(\.self).compactMap(display(of:)))
        recordUndo(touched.sorted())
        var detachedDisplays: Set<CGDirectDisplayID> = []
        for (display, members) in groups {
            for id in members {
                detachedDisplays.formUnion(detachWithoutRetile(id))
            }
            var layout = layouts[display] ?? fresh(display)
            let incoming = Set(members)
            let previous = layout.members.filter { !incoming.contains($0) }
            layout.members = members
            if let orientation = orientations[display] {
                layout.orientation = orientation
            }
            layouts[display] = layout
            for id in members {
                parking.claim(id)
            }
            park(previous)
            detachedDisplays.remove(display)
            retile(on: display)
        }
        for display in detachedDisplays {
            retile(on: display)
        }
        onChange?()
    }

    public func uuid(of display: CGDirectDisplayID) -> String? {
        knownUUIDs[display] ?? displays.uuid(display)
    }

    public func home(for member: BreathMember) -> CGDirectDisplayID? {
        guard let uuid = member.display else { return displays.displayContaining(member.frame)?.id }
        return displays.ordered().first { self.uuid(of: $0.id) == uuid }?.id
    }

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
            undoStack.removeAll { step in step.snapshots.contains { $0.display == display } }
            redoStack.removeAll { step in step.snapshots.contains { $0.display == display } }
            Log.info("display-departed", ["display": display, "parked": layout.members.count])
            onChange?()
        }

        for info in live where knownUUIDs[info.id] == nil {
            knownUUIDs[info.id] = displays.uuid(info.id)
        }

        for info in live {
            guard let uuid = knownUUIDs[info.id], let record = dormant[uuid] else { continue }
            dormant.removeValue(forKey: uuid)
            guard (layouts[info.id]?.members ?? []).isEmpty else { continue }
            let placed = allMembers
            let restorable = record.members.filter { id in
                model.window(id)?.isAlive == true && !placed.contains(id)
            }
            guard !restorable.isEmpty else { continue }
            recordUndo(info.id)
            for id in restorable {
                parking.claim(id)
            }
            layouts[info.id] = DisplayLayout(members: restorable, orientation: record.orientation)
            retile(on: info.id)
            Log.info("display-returned", ["display": info.id, "restored": restorable.count])
            onChange?()
        }

        for info in live {
            guard var layout = layouts[info.id], !layout.members.isEmpty else { continue }
            let bounds = displays.visibleFrame(info.bounds)
            guard let tiled = tiledFrames[info.id], tiled != bounds else { continue }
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
        tiledFrames = tiledFrames.filter { liveIDs.contains($0.key) }
        parking.followDisplays { model.window($0) }
    }

    @discardableResult
    public func undo() -> CGDirectDisplayID? {
        guard let step = undoStack.popLast() else { return nil }
        redoStack.append(Step(snapshots: step.snapshots.map { current($0.display) },
                              park: step.unpark, unpark: step.park))
        apply(step: step)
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

    private func apply(step: Step) {
        let arriving = Set(step.snapshots.flatMap(\.layout.members))
        for snapshot in step.snapshots {
            apply(snapshot, keeping: arriving)
        }
        for id in step.unpark {
            guard let window = model.window(id), window.isAlive else { continue }
            parking.unpark(window)
        }
        park(step.park.filter { !arriving.contains($0) })
        if !step.park.isEmpty || !step.unpark.isEmpty {
            onChange?()
        }
    }

    private func current(_ display: CGDirectDisplayID) -> Snapshot {
        Snapshot(display: display, layout: layouts[display] ?? fresh(display))
    }

    public func beginPlacement(phrase: LodePhase.Phrase?) {
        placing = true
        placingPhrase = phrase
        if !(phrase?.joins ?? false) {
            phraseStep = nil
        }
    }

    public func endPlacement() {
        placing = false
        placingPhrase = nil
    }

    private func recordUndo(_ display: CGDirectDisplayID) {
        recordUndo([display])
    }

    private func recordUndo(touching id: CGWindowID, on display: CGDirectDisplayID,
                            unparking: [CGWindowID] = [])
    {
        var displays = [display]
        if let source = self.display(of: id), source != display {
            displays.append(source)
        }
        recordUndo(displays, unparking: unparking)
    }

    private func recordUndo(_ displays: [CGDirectDisplayID],
                            unparking: [CGWindowID] = [])
    {
        let step = Step(snapshots: displays.map(current), unpark: unparking)
        if let phrase = placingPhrase, phrase.joins, let mark = phraseStep,
           mark.id == phrase.id, mark.edits == undoEdits
        {
            var joined = undoStack.removeLast()
            for snapshot in step.snapshots
                where !joined.snapshots.contains(where: { $0.display == snapshot.display })
            {
                joined.snapshots.append(snapshot)
            }
            joined.unpark += unparking
            undoStack.append(joined)
            phraseStep = (phrase.id, undoEdits)
            redoStack.removeAll()
            return
        }
        if undoStack.last == step {
            return
        }
        undoStack.append(step)
        if undoStack.count > 20 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
        if placing {
            phraseStep = placingPhrase.map { ($0.id, undoEdits) }
        }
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
        var detachedDisplays: Set<CGDirectDisplayID> = []
        for id in snapshot.layout.members {
            detachedDisplays.formUnion(detachWithoutRetile(id))
        }
        layouts[snapshot.display] = snapshot.layout
        for id in snapshot.layout.members {
            parking.claim(id)
        }
        park(previous)
        detachedDisplays.remove(snapshot.display)
        for display in detachedDisplays {
            retile(on: display)
        }
        retile(on: snapshot.display)
        onChange?()
    }

    private func detachWithoutRetile(_ id: CGWindowID) -> [CGDirectDisplayID] {
        var affected: [CGDirectDisplayID] = []
        for (display, var layout) in layouts where layout.members.contains(id) {
            layout.members.removeAll { $0 == id }
            layouts[display] = layout
            affected.append(display)
        }
        return affected
    }

    private func detach(_ id: CGWindowID) {
        for display in detachWithoutRetile(id) {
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

    public func retile(on display: CGDirectDisplayID) {
        guard var layout = layouts[display] else { return }
        layout.members.removeAll { model.window($0)?.isAlive != true }
        layouts[display] = layout
        let everyMember = allMembers
        placed = placed.filter { everyMember.contains($0.key) && !layout.members.contains($0.key) }
        let generation = (retileGenerations[display] ?? 0) + 1
        retileGenerations[display] = generation
        latestRetileGenerations.withLock { $0[display] = generation }
        guard !layout.members.isEmpty, let displayBounds = displays.ordered().first(where: { $0.id == display })?.bounds else { return }
        let bounds = displays.visibleFrame(displayBounds)
        tiledFrames[display] = bounds
        let frames = Tiling.frames(count: layout.members.count, in: bounds, orientation: layout.orientation)

        var moves: [(WindowModel.Window, CGRect)] = []
        for (id, frame) in zip(layout.members, frames) {
            guard let window = model.window(id), window.isAlive else { continue }
            moves.append((window, frame))
        }
        let members = layout.members
        let slices = moves.map { (id: $0.0.id, slice: $0.1) }
        perform(moves: moves, display: display, generation: generation) { [weak self] in
            self?.afterReading(members, on: display, generation: generation) { controller in
                controller.settle(slices, on: display, generation: generation)
                let later = MainQueueOnly(value: WeakRef(controller))
                onMain(after: .milliseconds(150)) {
                    later.value.object?.correctivePass(on: display, generation: generation)
                }
            }
        }
    }

    private func afterReading(_ ids: [CGWindowID], on display: CGDirectDisplayID, generation: Int,
                              _ then: @escaping (LayoutController) -> Void)
    {
        guard retileGenerations[display] == generation else { return }
        model.refreshFrames(ids) { [weak self] in
            guard let self, retileGenerations[display] == generation else { return }
            then(self)
        }
    }

    @discardableResult
    private func settle(_ slices: [(id: CGWindowID, slice: CGRect)],
                        on display: CGDirectDisplayID, generation: Int) -> Bool
    {
        var moves: [(WindowModel.Window, CGPoint)] = []
        for (id, slice) in slices {
            guard let window = model.window(id), window.isAlive,
                  let origin = Tiling.settledOrigin(of: window.frame, in: slice) else { continue }
            moves.append((window, origin))
        }
        guard !moves.isEmpty else { return false }
        let ids = moves.map(\.0.id)
        Log.info("layout-centered", ["display": display, "windows": ids])
        perform(positions: moves) { [weak self] in
            self?.afterReading(ids, on: display, generation: generation) { controller in
                controller.recordPlaced(on: display)
            }
        }
        return true
    }

    private func recordPlaced(on display: CGDirectDisplayID) {
        for id in layouts[display]?.members ?? [] {
            guard let window = model.window(id), window.isAlive else { continue }
            placed[id] = window.frame
        }
        onPlaced?(display)
    }

    public func onMoveLane(_ work: @escaping @Sendable () -> Void) {
        guard let moveQueue else { return work() }
        moveQueue.async(execute: work)
    }

    private let latestRetileGenerations = Locked<[CGDirectDisplayID: Int]>([:])

    private func perform(moves: [(WindowModel.Window, CGRect)],
                         display: CGDirectDisplayID,
                         generation: Int,
                         completion: @escaping () -> Void)
    {
        guard let moveQueue else {
            let began = ContinuousClock.now
            for (window, frame) in moves {
                mover.setFrame(window, frame)
            }
            onMoves?(began.secondsElapsed, moves.count)
            completion()
            return
        }
        let report = MainQueueOnly(value: onMoves)
        let done = MainQueueOnly(value: completion)
        let latest = latestRetileGenerations
        moveQueue.async { [mover] in
            guard latest.withLock({ $0[display] }) == generation else { return }
            let began = ContinuousClock.now
            for (window, frame) in moves {
                guard latest.withLock({ $0[display] }) == generation else { return }
                mover.setFrame(window, frame)
            }
            let took = began.secondsElapsed
            DispatchQueue.main.async {
                report.value?(took, moves.count)
                done.value()
            }
        }
    }

    private func perform(positions: [(WindowModel.Window, CGPoint)],
                         completion: @escaping () -> Void)
    {
        guard let moveQueue else {
            for (window, point) in positions {
                mover.setPosition(window, point)
            }
            completion()
            return
        }
        let done = MainQueueOnly(value: completion)
        moveQueue.async { [mover] in
            for (window, point) in positions {
                mover.setPosition(window, point)
            }
            DispatchQueue.main.async { done.value() }
        }
    }

    func runCorrectivePass(on display: CGDirectDisplayID) {
        correctivePass(on: display, generation: retileGenerations[display] ?? 0)
    }

    private func correctivePass(on display: CGDirectDisplayID, generation: Int) {
        guard let layout = layouts[display], !layout.members.isEmpty else { return }
        afterReading(layout.members, on: display, generation: generation) { controller in
            controller.correct(on: display, generation: generation)
        }
    }

    private func correct(on display: CGDirectDisplayID, generation: Int) {
        guard let layout = layouts[display], !layout.members.isEmpty else { return }
        let alive = layout.members.compactMap { model.window($0) }.filter(\.isAlive)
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
            if !settle(zip(alive, requested).map { (id: $0.id, slice: $1) },
                       on: display, generation: generation)
            {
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
        perform(moves: moves, display: display, generation: generation) { [weak self] in
            self?.afterReading(members, on: display, generation: generation) { controller in
                if !controller.settle(corrected, on: display, generation: generation) {
                    controller.recordPlaced(on: display)
                }
            }
        }
        Log.info("layout-corrective", ["display": display, "absorbed": alive.count - flexibleCount])
    }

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

    public func windowID(atDigit digit: Int, on display: CGDirectDisplayID) -> CGWindowID? {
        let ordered = orderedByPosition(on: display)
        guard !ordered.isEmpty else { return nil }
        if digit == 9 {
            return ordered.last
        }
        guard digit >= 1, digit <= ordered.count else { return nil }
        return ordered[digit - 1]
    }

    public func orderedByPosition(on display: CGDirectDisplayID) -> [CGWindowID] {
        let entries = (layouts[display]?.members ?? []).compactMap { id -> (id: CGWindowID, frame: CGRect)? in
            guard let window = model.window(id), window.isAlive else { return nil }
            return (id, window.frame)
        }
        return Tiling.indexOrder(entries, orientation: orientation(on: display))
    }

    public func worldOrderedByPosition() -> [CGWindowID] {
        displays.ordered().flatMap { orderedByPosition(on: $0.id) }
    }
}
