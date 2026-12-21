import AppKit
import LodestarShell

package final class EditorConsent {
    package static let tag = "editor-consent"
    static let sentence = "The editor reads what you write in every app to mark mistakes. "
        + "Your text stays on this Mac and is never kept"
    package static let draftTag = "draft-consent"
    package static let draftSentence = "The draft hears you with models that run on this Mac. "
        + "Your voice never leaves it"

    package let tag: String
    let sentence: String

    package init(tag: String = EditorConsent.tag, sentence: String = EditorConsent.sentence) {
        self.tag = tag
        self.sentence = sentence
    }

    package var present: (_ sentence: String, _ detail: String?, _ rows: [GuideRow]) -> Void = { _, _, _ in }
    package var isShowing: () -> Bool = { false }
    package var clear: () -> Void = {}
    package var accepted: () -> Void = {}
    package var declined: () -> Void = {}

    package static func mayAsk(answerable: Bool, openingUp: Bool, lessonUp: Bool, screenClear: Bool,
                               wanted: Bool) -> Bool
    {
        answerable && !openingUp && !lessonUp && (screenClear || wanted)
    }

    package static func cost(of engine: EditorEngine) -> String? {
        engine.memoryHeld.map { "\(EditorModels.status(for: engine)) · \($0)" }
    }

    package func ask(detail: String?) {
        present(sentence, detail, [
            GuideRow(keys: ["lode"], double: true, label: "Accept", action: { [weak self] in _ = self?.assent() }, lit: true),
            GuideRow(keys: ["lode", "⌫"], label: "Decline", action: { [weak self] in _ = self?.dismiss() }),
        ])
    }

    package func assent() -> Bool {
        guard isShowing() else { return false }
        clear()
        accepted()
        return true
    }

    package func dismiss() -> Bool {
        guard isShowing() else { return false }
        clear()
        declined()
        return true
    }

    package func withdraw() {
        if isShowing() {
            clear()
        }
    }
}
