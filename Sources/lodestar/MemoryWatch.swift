import Foundation
import LodestarCore
import Stoic
import StoicTime

final class MemoryWatch {
    static let look: TimeInterval = 15

    private let queue = DispatchQueue(label: "lodestar.memory", qos: .utility)
    private var plan = MemoryLogPlan()
    private var timer: DispatchSourceTimer?
    private var signal: DispatchSourceMemoryPressure?
    private let level: () -> MemoryLevel
    private let read: () -> MemoryReading
    private let models: () -> ModelsStats?

    init(level: @escaping () -> MemoryLevel = { .current },
         read: @escaping () -> MemoryReading = { MemoryReport.read() },
         models: @escaping () -> ModelsStats? = { ModelsClient.shared.memoryReading() })
    {
        self.level = level
        self.read = read
        self.models = models
    }

    func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 30, repeating: Self.look, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in self?.beat(at: Moment.now.date) }
        timer.resume()
        self.timer = timer
        let signal = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
        signal.setEventHandler { [weak self, weak signal] in
            guard let self, let event = signal?.data else { return }
            write(why: event.contains(.critical) ? "signal critical"
                : event.contains(.warning) ? "signal warning" : "signal normal")
        }
        signal.resume()
        self.signal = signal
    }

    func beat(at now: Date) {
        if let why = plan.why(at: now, level: level()) {
            write(why: why)
        }
    }

    private func write(why: String) {
        let reading = read()
        let models = models()
        Log.info("memory", ["why": why,
                            "footprint-mb": reading.footprintMB,
                            "peak-mb": reading.peakMB,
                            "models-footprint-mb": models.map { String($0.footprintMB) } ?? "none",
                            "mlx-active-mb": models?.mlxActiveMB.map(String.init) ?? "none",
                            "mlx-cache-mb": models?.mlxCacheMB.map(String.init) ?? "none",
                            "level": reading.level.name,
                            "free-pct": reading.freePercent,
                            "compressor-mb": reading.compressorMB,
                            "swap-mb": reading.swapMB,
                            "top": reading.topLine])
    }
}
