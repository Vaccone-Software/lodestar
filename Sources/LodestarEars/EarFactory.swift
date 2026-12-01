import Foundation

public enum EarFactory {
    public static func make(_ name: String, folder: URL,
                            qwen: ((String, URL) -> SettlingEar?)? = nil) -> SettlingEar? {
        switch name {
        case ParakeetEar.Variant.v2.name: return ParakeetEar(.v2, folder: folder)
        case ParakeetEar.Variant.v3.name: return ParakeetEar(.v3, folder: folder)
        case _ where QwenEarFiles.manifest(for: name) != nil: return qwen?(name, folder)
        default: return nil
        }
    }
}
