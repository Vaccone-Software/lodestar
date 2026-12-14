import Foundation
import LodestarText

public enum EditingStyleMigration {
    @discardableResult
    public static func run(ranBefore: Bool, state: StateStore, config: URL = Config.file) throws -> Bool {
        guard state.isKnown, !state.editingStyleSettled else { return false }
        var written = false
        if ranBefore, state.bootWarning == nil {
            let path = ["draft", "editing-style"]
            try Config.edit(in: config) { tree in
                guard tree.value(at: path) == nil else { return tree }
                guard let kept = Json.setting(tree, path: path, to: .string(Draft.EditingStyle.vim.rawValue)) else {
                    throw Config.EditError.unparsed(path.joined(separator: "."))
                }
                written = true
                return kept
            }
        }
        state.settleEditingStyle()
        return written
    }
}
