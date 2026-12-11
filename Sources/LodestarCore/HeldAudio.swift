import Foundation
import Synchronization

public final class HeldAudio: Sendable {
    private struct Held {
        var samples: [Float] = []
        var rate: Double = 16000
    }

    private let held = Mutex(Held())
    public static let cap = 16000 * 60 * 30

    public init() {}

    public func clear() {
        held.withLock { $0.samples.removeAll(keepingCapacity: false) }
    }

    public func append(_ more: some Collection<Float>, rate: Double) {
        held.withLock { held in
            if held.samples.isEmpty {
                held.rate = rate
            }
            guard held.samples.count < Self.cap else { return }
            held.samples.append(contentsOf: more.prefix(Self.cap - held.samples.count))
        }
    }

    public var seconds: Double {
        held.withLock { Double($0.samples.count) / $0.rate }
    }

    public func slice(from start: Double, to end: Double) -> [Float] {
        let (piece, rate) = held.withLock { held -> ([Float], Double) in
            let rate = held.rate
            let lower = max(0, min(held.samples.count, Int(start * rate)))
            let upper = max(lower, min(held.samples.count, Int(end * rate)))
            return (Array(held.samples[lower ..< upper]), rate)
        }
        guard rate != 16000, !piece.isEmpty else { return piece }
        let count = Int(Double(piece.count) * 16000 / rate)
        return (0 ..< count).map { i in
            let x = Double(i) * rate / 16000
            let a = Int(x), b = min(piece.count - 1, a + 1)
            let t = Float(x - Double(a))
            return piece[min(a, piece.count - 1)] * (1 - t) + piece[b] * t
        }
    }
}
