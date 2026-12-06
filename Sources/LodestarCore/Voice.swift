import Accelerate
import Foundation
import Stoic
import StoicTime

public struct VoiceStats: Codable, Equatable, Sendable {
    public var seconds: Double
    public var speechSeconds: Double
    public var voicedSeconds: Double
    public var pauses: Moments
    public var f0: Moments?
    public var f0SpreadSemitones: Double?
    public var intensity: Moments?
    public var jitter: Double?
    public var shimmer: Double?
    public var cyclePairs: Int
    public var hnr: Moments?
    public var speechRate: Double?
    public var articulationRate: Double?
    public var words: Int
    public var mic: String?
    public var mixed: Bool?

    public static let rate = 16000.0
    static let frame = 640
    static let hop = 160
    static let minLag = 32
    static let maxLag = 213
    static let voicingThreshold: Float = 0.45
    static let pauseFloor = 0.25

    public static func analyse(_ samples: [Float], words: Int, mic: String? = nil, mixed: Bool? = nil) -> VoiceStats? {
        guard samples.count >= frame else { return nil }
        let count = (samples.count - frame) / hop + 1
        let hopSeconds = Double(hop) / rate
        var dbs = [Float](repeating: -160, count: count)
        var lags = [Float](repeating: 0, count: count)
        var clarity = [Float](repeating: 0, count: count)
        var centred = [Float](repeating: 0, count: frame)
        samples.withUnsafeBufferPointer { all in
            for i in 0 ..< count {
                let start = all.baseAddress! + i * hop
                var mean: Float = 0
                vDSP_meanv(start, 1, &mean, vDSP_Length(frame))
                var negative = -mean
                vDSP_vsadd(start, 1, &negative, &centred, 1, vDSP_Length(frame))
                var power: Float = 0
                vDSP_measqv(centred, 1, &power, vDSP_Length(frame))
                dbs[i] = 10 * log10(max(power, 1e-16))
                let (lag, r) = pitch(centred)
                lags[i] = lag
                clarity[i] = r
            }
        }
        let sorted = dbs.sorted()
        let floor = sorted[count / 10]
        let loud = sorted[min(count - 1, count * 95 / 100)]
        let threshold = max(min(floor + 12, loud - 25), -70)
        let sounding = dbs.map { $0 >= threshold }
        let speechFrames = sounding.filter(\.self).count
        guard Double(speechFrames) * hopSeconds >= 1 else { return nil }
        let voiced = (0 ..< count).map { sounding[$0] && clarity[$0] >= voicingThreshold && lags[$0] > 0 }

        var f0 = Moments(), semis = Moments(), intensity = Moments(), hnr = Moments()
        for i in 0 ..< count where sounding[i] {
            intensity.add(Double(dbs[i]))
        }
        var f0s: [Double] = []
        for i in 0 ..< count where voiced[i] {
            let hz = rate / Double(lags[i])
            f0s.append(hz)
            f0.add(hz)
            let r = Double(min(clarity[i], 0.9999))
            hnr.add(10 * log10(r / (1 - r)))
        }
        if let median = f0s.sorted().dropFirst(f0s.count / 2).first {
            for hz in f0s {
                semis.add(12 * log2(hz / median))
            }
        }

        var pauses = Moments()
        if let first = sounding.firstIndex(of: true), let last = sounding.lastIndex(of: true) {
            var run = 0
            for i in first ... last {
                if sounding[i] {
                    if Double(run) * hopSeconds >= pauseFloor {
                        pauses.add(Double(run) * hopSeconds)
                    }; run = 0
                } else {
                    run += 1
                }
            }
        }
        let span = (sounding.lastIndex(of: true).map { Double($0 + 1) } ?? 0) * hopSeconds
            - (sounding.firstIndex(of: true).map(Double.init) ?? 0) * hopSeconds

        let cycles = perturbation(samples, lags: lags, voiced: voiced)
        let speechSeconds = Double(speechFrames) * hopSeconds
        return VoiceStats(
            seconds: Double(samples.count) / rate, speechSeconds: speechSeconds,
            voicedSeconds: Double(voiced.filter(\.self).count) * hopSeconds, pauses: pauses,
            f0: f0.n > 0 ? f0 : nil, f0SpreadSemitones: semis.sd,
            intensity: intensity.n > 0 ? intensity : nil,
            jitter: cycles.jitter, shimmer: cycles.shimmer, cyclePairs: cycles.pairs,
            hnr: hnr.n > 0 ? hnr : nil,
            speechRate: words > 0 && span > 0 ? Double(words) / span : nil,
            articulationRate: words > 0 ? Double(words) / speechSeconds : nil,
            words: words, mic: mic, mixed: mixed,
        )
    }

    static func pitch(_ x: [Float]) -> (lag: Float, r: Float) {
        let n = x.count
        var best: (lag: Int, r: Float) = (0, 0)
        var rs = [Float](repeating: 0, count: maxLag + 2)
        x.withUnsafeBufferPointer { p in
            let base = p.baseAddress!
            for lag in (minLag - 1) ... (maxLag + 1) {
                let length = vDSP_Length(n - lag)
                var dot: Float = 0, e0: Float = 0, e1: Float = 0
                vDSP_dotpr(base, 1, base + lag, 1, &dot, length)
                vDSP_svesq(base, 1, &e0, length)
                vDSP_svesq(base + lag, 1, &e1, length)
                let r = e0 > 0 && e1 > 0 ? dot / (e0 * e1).squareRoot() : 0
                rs[lag] = r
                if (minLag ... maxLag).contains(lag), r > best.r {
                    best = (lag, r)
                }
            }
        }
        guard best.lag > 0 else { return (0, 0) }
        var lag = best.lag
        for candidate in minLag ..< best.lag where rs[candidate] >= best.r * 0.9
            && rs[candidate] >= rs[candidate - 1] && rs[candidate] >= rs[candidate + 1]
        {
            lag = candidate
            break
        }
        let (a, b, c) = (rs[lag - 1], rs[lag], rs[lag + 1])
        let denominator = a - 2 * b + c
        let shift = denominator != 0 ? 0.5 * (a - c) / denominator : 0
        return (Float(lag) + max(-0.5, min(0.5, shift)), b)
    }

    static func perturbation(_ x: [Float], lags: [Float], voiced: [Bool])
        -> (jitter: Double?, shimmer: Double?, pairs: Int)
    {
        var periodDiff = 0.0, periodSum = 0.0, ampDiff = 0.0, ampSum = 0.0, pairs = 0
        var i = 0
        while i < voiced.count {
            guard voiced[i] else { i += 1; continue }
            var j = i
            while j < voiced.count, voiced[j] {
                j += 1
            }
            defer { i = j }
            guard j - i >= 3 else { continue }
            let end = min(x.count, (j - 1) * hop + frame)
            guard var mark = peak(x, from: i * hop, to: min(end, i * hop + frame))?.at else { continue }
            var cycles: [(period: Double, amplitude: Double)] = []
            while true {
                let frameIndex = min(j - 1, max(i, mark / hop))
                let expected = Double(lags[frameIndex])
                guard expected > 0 else { break }
                let length = Int(expected.rounded())
                let low = mark + Int(0.8 * expected), high = mark + Int(1.25 * expected)
                guard high + length < end,
                      let best = repeatAt(x, cycle: mark, length: length, from: low, to: high),
                      best.r >= 0.6 else { break }
                let span = x[max(0, mark - length / 2) ..< min(x.count, mark + length - length / 2)]
                cycles.append((best.offset, Double((span.max() ?? 0) - (span.min() ?? 0))))
                mark += Int(best.offset.rounded())
            }
            guard cycles.count >= 2 else { continue }
            for k in 1 ..< cycles.count {
                let (p1, a1) = cycles[k - 1], (p2, a2) = (cycles[k].period, cycles[k].amplitude)
                let periods = (p1 / rate, p2 / rate)
                guard (0.002 ... 0.01333).contains(periods.0), (0.002 ... 0.01333).contains(periods.1),
                      max(p1, p2) / min(p1, p2) < 1.3, a1 > 0, a2 > 0, max(a1, a2) / min(a1, a2) < 1.6
                else { continue }
                periodDiff += abs(periods.1 - periods.0)
                periodSum += (periods.0 + periods.1) / 2
                ampDiff += abs(a2 - a1)
                ampSum += (a1 + a2) / 2
                pairs += 1
            }
        }
        guard pairs > 0, periodSum > 0, ampSum > 0 else { return (nil, nil, 0) }
        return (periodDiff / periodSum, ampDiff / ampSum, pairs)
    }

    static func repeatAt(_ x: [Float], cycle: Int, length: Int, from: Int, to: Int) -> (offset: Double, r: Float)? {
        guard length > 0, from > cycle, to > from, to + length <= x.count else { return nil }
        var rs: [Float] = []
        x.withUnsafeBufferPointer { p in
            let base = p.baseAddress!
            var e0: Float = 0
            vDSP_svesq(base + cycle, 1, &e0, vDSP_Length(length))
            for start in from ... to {
                var dot: Float = 0, e1: Float = 0
                vDSP_dotpr(base + cycle, 1, base + start, 1, &dot, vDSP_Length(length))
                vDSP_svesq(base + start, 1, &e1, vDSP_Length(length))
                rs.append(e0 > 0 && e1 > 0 ? dot / (e0 * e1).squareRoot() : 0)
            }
        }
        guard let index = rs.indices.max(by: { rs[$0] < rs[$1] }) else { return nil }
        var shift: Float = 0
        if index > 0, index < rs.count - 1 {
            let (a, b, c) = (rs[index - 1], rs[index], rs[index + 1])
            let denominator = a - 2 * b + c
            if denominator != 0 {
                shift = max(-0.5, min(0.5, 0.5 * (a - c) / denominator))
            }
        }
        return (Double(from + index - cycle) + Double(shift), rs[index])
    }

    private static func peak(_ x: [Float], from: Int, to: Int) -> (at: Int, amplitude: Float)? {
        guard from >= 0, to > from, to <= x.count else { return nil }
        var best = from
        for k in from ..< to where x[k] > x[best] {
            best = k
        }
        return (best, x[best])
    }
}

public extension VoiceStats {
    struct Summary: Equatable {
        public var drafts = 0
        public var f0: Double?
        public var jitter: Double?
        public var shimmer: Double?
        public var hnr: Double?
        public var rate: Double?
    }

    static func summary(events: [ObservationEvent], days: Int, now: Date = Moment.now.date) -> Summary? {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let voices = events.filter { $0.kind == .voice && $0.t >= cutoff }.compactMap(\.voice)
        guard !voices.isEmpty else { return nil }
        func median(_ values: [Double]) -> Double? {
            values.isEmpty ? nil : HoldWindow.quantile(values.sorted(), 0.5)
        }
        return Summary(drafts: voices.count, f0: median(voices.compactMap { $0.f0?.mean }),
                       jitter: median(voices.compactMap(\.jitter)), shimmer: median(voices.compactMap(\.shimmer)),
                       hnr: median(voices.compactMap { $0.hnr?.mean }), rate: median(voices.compactMap(\.speechRate)))
    }
}
