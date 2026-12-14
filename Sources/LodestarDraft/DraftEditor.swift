import AppKit
import LodestarEditor
import LodestarLanguage
import LodestarRecords
import LodestarShell

package final class DraftEditor: EditorLens {
    package weak var draft: DraftController?
    package var observations: ObservationStore?
    package var learnName: (String) -> Void = { _ in }

    package private(set) var enabled = false
    private var engine = EditorEngine.standard
    private var modelReady = false
    private let session = EditorSession()
    private let proofreader: EditorProofreader
    private let clock: Clock
    private let memoryLevel: () -> MemoryLevel

    private var text = ""
    private var caret: Int?
    private var ghost = false
    private var issues: [EditorIssue] = []
    private var queue: [String] = []
    private var inFlight: Set<String> = []
    private var working = false
    private var pauseWork: DispatchWorkItem?

    package init(proofreader: EditorProofreader, clock: Clock = .live, memoryLevel: @escaping () -> MemoryLevel = { .current }) {
        self.proofreader = proofreader
        self.clock = clock
        self.memoryLevel = memoryLevel
    }

    private var modelHeld: Bool {
        proofreader.memoryHold.holds(at: clock.now(), level: memoryLevel())
    }

    package func apply(enabled: Bool, engine: EditorEngine, language: String, vocabulary: [String], modelReady: Bool) {
        self.enabled = enabled
        self.engine = engine
        self.modelReady = engine.usesModel && modelReady
        session.language = language
        session.guards = EditorGuards(vocabulary: Set(vocabulary))
        if !enabled {
            issues = []
        }
        refresh()
    }

    package func textChanged(_ text: String, caret: Int, ghost: Bool) -> [NSRange] {
        let edited = text != self.text
        self.text = text
        self.caret = caret
        self.ghost = ghost
        guard enabled else { return [] }
        issues = session.issues(text: text, caret: caret)
        ask(paused: false)
        pauseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.ask(paused: true) }
        pauseWork = work
        clock.after(EditorController.pause, work)
        return ghost ? [] : issues.map(\.range)
    }

    private func refresh() {
        guard let draft, draft.isOpen else { return }
        issues = enabled ? session.issues(text: text, caret: caret) : []
        draft.setEditorMarks(ghost ? [] : issues.map(\.range))
    }

    private func ask(paused: Bool) {
        guard enabled, modelReady, !ghost, !modelHeld else { return }
        let fresh = session.sentencesToCheck(text: text, caret: caret, paused: paused).filter { !inFlight.contains($0) }
        inFlight.formUnion(fresh)
        queue = fresh + queue
        drain()
    }

    private func drain() {
        guard !working, !modelHeld, let next = queue.first else { return }
        queue.removeFirst()
        guard EditorController.holds(text, sentence: next) else {
            inFlight.remove(next)
            drain()
            return
        }
        working = true
        let proofreader = proofreader
        Task { @MainActor [weak self] in
            let corrected = await proofreader.correct(next)
            guard let self else { return }
            working = false
            inFlight.remove(next)
            if corrected == nil, modelHeld {
                return
            }
            session.record(sentence: next, corrected: corrected)
            refresh()
            drain()
        }
    }

    package var lensMarks: [EditorController.Mark] {
        guard enabled, !ghost, let draft else { return [] }
        let rects = draft.editorRects(for: issues.map(\.range))
        let marks = zip(issues, rects).compactMap { issue, rect in rect.map { EditorController.Mark(issue: issue, rect: $0) } }
        return EditorController.nearestFirst(marks, caret: caret)
    }

    package var lensCanvas: CGRect? {
        draft?.editorCanvas
    }

    package func fix(_ mark: EditorController.Mark, completion: @escaping (Bool) -> Void) {
        let issue = mark.issue
        guard let draft, draft.editorReplace(issue.range, expected: issue.original, with: issue.replacement) else {
            completion(false)
            return
        }
        observations?.edited(action: "applied", kind: issue.kind.rawValue, app: "draft", via: "keys", at: clock.now())
        completion(true)
    }

    package func fixAll(_ marks: [EditorController.Mark], completion: @escaping (Int) -> Void) {
        guard let draft else { completion(0); return }
        let order = EditorController.fixOrder(marks.map(\.issue))
        let read = draft.editorReplace(order.map { ($0.range, $0.original, $0.replacement) })
        let landed = zip(order, read).filter(\.1).map(\.0)
        for issue in landed {
            observations?.edited(action: "applied", kind: issue.kind.rawValue, app: "draft", via: "all", at: clock.now())
        }
        completion(landed.count)
    }

    package func ignore(_ mark: EditorController.Mark) {
        settle(mark, learning: false)
    }

    package func learn(_ mark: EditorController.Mark) {
        settle(mark, learning: true)
    }

    private func settle(_ mark: EditorController.Mark, learning: Bool) {
        let issue = mark.issue
        let learns = learning && EditorController.isName(issue, language: session.language)
        if learns {
            learnName(EditorController.word(issue))
        } else {
            session.dismissOnce(issue, in: text)
        }
        observations?.edited(action: "dismissed", kind: learns ? "name" : "sentence", app: "draft", via: "keys",
                             at: clock.now())
        issues.removeAll { $0 == issue }
        draft?.setEditorMarks(issues.map(\.range))
    }

    package func spellKey(on range: NSRange, keep: Bool) {
        guard let issue = issues.first(where: { $0.range == range }) else { return }
        let mark = EditorController.Mark(issue: issue, rect: .zero)
        if keep {
            learn(mark)
        } else {
            fix(mark) { _ in }
        }
    }
}
