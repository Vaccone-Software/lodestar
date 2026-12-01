import Foundation

extension Duration {
    public var inSeconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) * 1e-18
    }
}

extension ContinuousClock.Instant {
    public var secondsElapsed: Double { duration(to: .now).inSeconds }

    public var millisecondsElapsed: Int { Int(secondsElapsed * 1000) }
}
