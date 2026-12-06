import Foundation
import StoicStore

public struct FeedbackEntry: Codable, Equatable, Sendable {
    public static let schema = 1

    public var schema: Int
    public var feedback: Feedback

    public init(_ feedback: Feedback) {
        schema = Self.schema
        self.feedback = feedback
    }

    public struct Unreadable: Error, Equatable {
        public var why: String
    }

    public static let codec = OutboxCodec<FeedbackEntry>(
        encode: { entry in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try [UInt8](encoder.encode(entry))
        },
        decode: { bytes in
            let entry = try JSONDecoder().decode(FeedbackEntry.self, from: Data(bytes))
            guard entry.schema >= Self.schema else {
                throw Unreadable(why: "schema \(entry.schema) is older than the first")
            }
            return entry
        },
    )
}
