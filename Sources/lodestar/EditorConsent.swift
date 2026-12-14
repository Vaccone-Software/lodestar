import AppKit
import LodestarShell

final class EditorConsent {
    static let tag = "editor-consent"
    static let sentence = "The editor reads what you write in every app to mark mistakes. "
        + "Your text stays on this Mac and is never kept"
    static let draftTag = "draft-consent"
    static let draftSentence = "The draft hears you with models that run on this Mac. "
        + "Your voice never leaves it"

    let tag: String
    let sentence: String

    init(tag: String = EditorConsent.tag, sentence: String = EditorConsent.sentence) {
        self.tag = tag
        self.sentence = sentence
    }

    var present: (_ sentence: String, _ detail: String, _ rows: [GuideRow]) -> Void = { _, _, _ in }
    var isShowing: () -> Bool = { false }
    var clear: () -> Void = {}
    var accepted: () -> Void = {}
    var declined: () -> Void = {}

    func ask(detail: String) {
        present(sentence, detail, [
            GuideRow(keys: ["lode"], double: true, label: "Accept", action: { [weak self] in _ = self?.assent() }, lit: true),
            GuideRow(keys: ["lode", "⌫"], label: "Decline", action: { [weak self] in _ = self?.dismiss() }),
        ])
    }

    func assent() -> Bool {
        guard isShowing() else { return false }
        clear()
        accepted()
        return true
    }

    func dismiss() -> Bool {
        guard isShowing() else { return false }
        clear()
        declined()
        return true
    }

    func withdraw() {
        if isShowing() {
            clear()
        }
    }
}
