import AppKit
import LodestarCore
import LodestarDraft
import LodestarEditor
import LodestarNavigator
import LodestarRecords
import LodestarShell

struct Voice {
    let assent: () -> Bool
    let dismiss: () -> Bool
}

enum SurfaceWiring {
    static func wire(engine: HotkeyEngine, hud: HUD, coach: CoachController,
                     voices: [Voice], clock: Clock = .live)
    {
        coach.engineQuiet = { [weak engine] in engine?.isQuiet ?? false }
        coach.showChip = { [weak hud, weak coach] chip in
            let keymap = Coach.Keymap.parse(chip.headline)
            if let keymap, let hud {
                let apps = keymap.target.components(separatedBy: " + ")
                hud.showCoach(CoachCard.Offer(
                    sentence: chip.sentence.isEmpty ? chip.headline : chip.sentence,
                    icons: apps.compactMap { hud.appIcon($0) },
                    name: apps.map(CoachCard.displayName).joined(separator: " and "),
                    address: keymap.keys,
                    record: CoachCard.record(from: chip.evidence),
                    accept: { [weak coach] in coach?.lodeDoubleTapped() },
                    decline: { [weak coach] in _ = coach?.lodeDelete() },
                ))
                return
            }
            hud?.showVoice(
                sentence: chip.sentence.isEmpty ? chip.headline : chip.sentence,
                keymap: keymap,
                detail: keymap == nil ? Coach.sentenceCase("\(chip.headline) · \(chip.evidence)") : chip.evidence,
                rows: [
                    GuideRow(keys: ["lode"], double: true, label: "Accept",
                             action: { [weak coach] in coach?.lodeDoubleTapped() }, lit: true),
                    GuideRow(keys: ["lode", "⌫"], label: "Decline",
                             action: { [weak coach] in _ = coach?.lodeDelete() }),
                ],
                owner: .coach,
            )
        }
        coach.note = { [weak hud] sentence in
            hud?.showVoice(sentence: sentence, detail: nil, rows: [], owner: .flash,
                           seconds: Readability.flashSeconds(for: sentence))
        }
        coach.hideChip = { [weak hud] in hud?.hide(.coach) }
        coach.ownsSurface = { [weak hud] in hud?.owner == .coach }
        coach.inputWasHuman = { [weak engine] in engine?.actingInputWasHuman ?? true }
        coach.humanIdle = { [weak engine] in
            guard let engine else { return 0 }
            return clock.now().timeIntervalSince(engine.lastHumanInputAt)
        }
        coach.flash = { [weak hud] text in hud?.flash(text) }
        hud.onTakeover = { [weak coach] in coach?.surfaceClaimed() }
        engine.onSurfaceClaimed = { [weak coach] in coach?.surfaceClaimed() }
        engine.onLodeDoubleTap = { [weak coach] in
            for voice in voices where voice.assent() {
                return
            }
            coach?.lodeDoubleTapped()
        }
        engine.coachDelete = { [weak coach] in
            for voice in voices where voice.dismiss() {
                return true
            }
            return coach?.lodeDelete() ?? false
        }
    }

    /// Write on the next main-loop turn: a write inside the engine keystroke trips Swift exclusivity enforcement.
    static func wireEditors(engine: HotkeyEngine, draft: DraftController, app: EditorController,
                            inDraft: DraftEditor, learn: @escaping (String) -> Void)
    {
        let learnAfterTheKey: (String) -> Void = { word in DispatchQueue.main.async { learn(word) } }
        app.learnName = learnAfterTheKey
        inDraft.learnName = learnAfterTheKey
        draft.learnWord = learnAfterTheKey
        inDraft.draft = draft
        draft.onTextChange = { [weak inDraft] text, caret, ghost in
            inDraft?.textChanged(text, caret: caret, ghost: ghost) ?? []
        }
        draft.onSpellKey = { [weak inDraft] range, keep in inDraft?.spellKey(on: range, keep: keep) }
        engine.appEditor = app
        engine.draftEditor = inDraft
    }
}
