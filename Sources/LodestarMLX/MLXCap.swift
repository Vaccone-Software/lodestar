import Foundation
import MLX
import Synchronization

/// MLX's default cache keeps up to 1.5x the GPU working set; a 64 MB cap measured no slower.
public enum MLXCap {
    public static let bytes = 64 << 20

    private static let applied = Mutex(false)

    public static func apply() {
        applied.withLock { applied in
            guard !applied else { return }
            Memory.cacheLimit = bytes
            applied = true
        }
    }

    public static func reading() -> (activeMB: Int, cacheMB: Int)? {
        guard applied.withLock({ $0 }) else { return nil }
        return (Memory.activeMemory >> 20, Memory.cacheMemory >> 20)
    }
}
