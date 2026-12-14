import Foundation

public enum EditorRegion {
    public static let choices: [(code: String, name: String)] = [
        ("en_US", "English (US)"), ("en_GB", "English (UK)"), ("en_CA", "English (Canada)"),
        ("en_AU", "English (Australia)"), ("en_NZ", "English (New Zealand)"), ("en_IN", "English (India)"),
        ("en_ZA", "English (South Africa)"), ("en_SG", "English (Singapore)"),
    ]

    static let british: Set<String> = ["IE", "MT", "HK", "NG", "KE", "PK", "BD", "LK", "JM"]

    public static func inferred(preferredLanguages: [String] = Locale.preferredLanguages,
                                region: String? = Locale.current.region?.identifier) -> String
    {
        for language in preferredLanguages {
            let parts = language.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
            guard parts.first == "en" else { continue }
            let place = parts.dropFirst().first { $0.count == 2 && $0 == $0.uppercased() } ?? region
            guard let place else { return "en_US" }
            if choices.contains(where: { $0.code == "en_\(place)" }) {
                return "en_\(place)"
            }
            return british.contains(place) ? "en_GB" : "en_US"
        }
        return "en_US"
    }

    public static func instruction(for code: String) -> String? {
        switch code {
        case "en_US": nil
        case "en_CA": "Use Canadian spelling, as in colour and organize; do not change it to American spelling."
        default: "Use British spelling, as in colour and organise; do not change it to American spelling."
        }
    }
}
