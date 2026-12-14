import Foundation
import LodestarCore
import LodestarEditor
import LodestarLanguage
import LodestarShell
import Stoic
import StoicTime

final class MemoryWatch {
    static let look: TimeInterval = 60

    private let queue = DispatchQueue(label: "lodestar.memory", qos: .utility)
    private var plan = MemoryLogPlan()
    private var timer: DispatchSourceTimer?
    private var signal: DispatchSourceMemoryPressure?
    private let level: () -> MemoryLevel
    private let read: (Int) -> MemoryReading
    private let models: () -> ModelsStats?

    convenience init(level: @escaping () -> MemoryLevel = { .current },
                     models: @escaping () -> ModelsStats? = { ModelsClient.shared.memoryReading() })
    {
        self.init(level: level, readTop: { MemoryReport.read(topCount: $0) }, models: models)
    }

    init(level: @escaping () -> MemoryLevel = { .current },
         read: @escaping () -> MemoryReading,
         models: @escaping () -> ModelsStats? = { ModelsClient.shared.memoryReading() })
    {
        self.level = level
        self.read = { _ in read() }
        self.models = models
    }

    init(level: @escaping () -> MemoryLevel,
         readTop: @escaping (Int) -> MemoryReading,
         models: @escaping () -> ModelsStats?)
    {
        self.level = level
        read = readTop
        self.models = models
    }

    func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 30, repeating: Self.look, leeway: .seconds(15))
        timer.setEventHandler { [weak self] in
            guard let self, !SessionActivity.shared.isQuiet else { return }
            beat(at: Moment.now.date)
        }
        timer.resume()
        self.timer = timer
        let signal = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
        signal.setEventHandler { [weak self, weak signal] in
            guard let self, let event = signal?.data else { return }
            let urgent = event.contains(.critical) || event.contains(.warning)
            write(why: event.contains(.critical) ? "signal critical"
                : event.contains(.warning) ? "signal warning" : "signal normal",
                topCount: urgent ? 6 : 0)
        }
        signal.resume()
        self.signal = signal
    }

    func beat(at now: Date) {
        let current = level()
        if let why = plan.why(at: now, level: current) {
            let includeTop = why == "start" || current != .normal
            write(why: why, topCount: includeTop ? 6 : 0)
        }
    }

    private func write(why: String, topCount: Int) {
        let reading = read(topCount)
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
