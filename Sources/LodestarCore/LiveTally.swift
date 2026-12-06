import Foundation

public struct LiveTally: Equatable, Sendable {
    public private(set) var samples = 0
    public private(set) var peak: Float = 0
    public private(set) var chunks = 0
    public private(set) var pieces = 0
    public private(set) var phrases = 0
    public private(set) var refused = 0
    public private(set) var failures = 0
    public private(set) var firstFailure: String?

    public static let sampleRate = 16000.0

    public init() {}

    public mutating func gave(_ audio: [Float]) {
        samples += audio.count
        for sample in audio {
            peak = max(peak, abs(sample))
        }
    }

    public mutating func heard(chunks: Int, pieces: Int) {
        self.chunks += chunks
        self.pieces += pieces
    }

    public mutating func settled(_ count: Int = 1) {
        phrases += count
    }

    public mutating func notCurrent() {
        refused += 1
    }

    public mutating func failed(_ error: String) {
        failures += 1
        if firstFailure == nil {
            firstFailure = error
        }
    }

    public var fields: [(key: String, value: Any)] {
        var out: [(key: String, value: Any)] = [
            ("seconds", (Double(samples) / Self.sampleRate * 10).rounded() / 10),
            ("peakDb", peak > 0 ? Int((20 * log10(Double(peak))).rounded()) : -140),
            ("chunks", chunks),
            ("pieces", pieces),
            ("phrases", phrases),
        ]
        if refused > 0 {
            out.append(("refused", refused))
        }
        if failures > 0 {
            out.append(("failures", failures))
            if let firstFailure {
                out.append(("failure", firstFailure))
            }
        }
        return out
    }
}
