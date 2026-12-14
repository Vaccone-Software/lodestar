import Foundation
import LodestarCore
import LodestarEditor
import Stoic
#if canImport(FoundationModels)
    import FoundationModels
#endif

package enum SettingsAsk {
    package static var available: Bool {
        EditorEngine.appleIntelligence
    }

    /// Apple's on-device model answers in about 1 s when loaded and about 3 s when macOS must load it.
    static let deadline: Duration = .seconds(5)

    static let instructions = """
    You help a person find one setting in the Mac app Lodestar. The list is grouped by \
    place, each place named with what it is about, and each setting is its place and \
    name, then what it does. Choose the one setting the request is about. \
    Examples: "make scrolling slower" is Scroll speed. "never save what I copy in my \
    password manager" is Excluded apps. "which microphone does dictation use" is \
    Microphone. "turn off the grammar checker" is Editor. If nothing fits, choose none.
    """

    static func bounded(clock: AnyClock? = nil,
                        _ ask: @escaping @Sendable () async throws -> String?) async -> String?
    {
        do {
            return try await withTimeout(deadline, clock: clock, label: "settings.ask") { try await ask() }
        } catch {
            Log.info("settings", ["ask": "no answer", "error": "\(type(of: error))"])
            return nil
        }
    }

    package static func answer(_ question: String, catalog: String, choices: [String],
                               completion: @escaping (String?) -> Void)
    {
        #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                Task(priority: .medium) {
                    let reply = await bounded { try await pick(question, catalog: catalog, choices: choices) }
                    await MainActor.run { completion(reply == "none" ? nil : reply) }
                }
                return
            }
        #endif
        completion(nil)
    }

    #if canImport(FoundationModels)
        @available(macOS 26.0, *)
        private static func pick(_ question: String, catalog: String, choices: [String]) async throws -> String? {
            let session = LanguageModelSession(model: SystemLanguageModel.default,
                                               instructions: instructions + "\n\n" + catalog)
            let choice = DynamicGenerationSchema(name: "Choice", properties: [
                .init(name: "setting", schema: DynamicGenerationSchema(name: "Setting", anyOf: choices + ["none"])),
            ])
            let schema = try GenerationSchema(root: choice, dependencies: [])
            let response = try await session.respond(to: question, schema: schema,
                                                     options: GenerationOptions(temperature: 0))
            return try response.content.value(String.self, forProperty: "setting")
        }
    #endif
}
