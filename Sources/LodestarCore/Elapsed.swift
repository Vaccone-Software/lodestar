import Foundation

public extension Duration {
    var inSeconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) * 1e-18
    }
}

public extension ContinuousClock.Instant {
    var secondsElapsed: Double {
        duration(to: .now).inSeconds
    }

    var millisecondsElapsed: Int {
        Int(secondsElapsed * 1000)
    }
}
