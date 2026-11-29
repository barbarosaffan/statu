import Foundation

/// Pure, deterministic health evaluator with sustained-duration hysteresis so
/// brief bursts never cause noisy false alarms while real bottlenecks surface immediately.
public struct HealthEngine: Sendable {
    public struct Config: Sendable {
        public var cpuAttentionThreshold: Double = 0.82
        public var cpuAttentionRecover: Double = 0.72
        public var cpuAttentionDuration: TimeInterval = 9
        public var cpuCriticalThreshold: Double = 0.94
        public var cpuCriticalRecover: Double = 0.85
        public var cpuCriticalDuration: TimeInterval = 15

        public var gpuAttentionThreshold: Double = 0.88
        public var gpuAttentionRecover: Double = 0.75
        public var gpuAttentionDuration: TimeInterval = 12

        public var swapAttentionBytes: UInt64 = 4 * 1024 * 1024 * 1024 // 4 GB
        public var swapCriticalBytes: UInt64 = 12 * 1024 * 1024 * 1024 // 12 GB

        public var tempAttentionC: Double = 90
        public var tempAttentionRecoverC: Double = 82
        public var tempAttentionDuration: TimeInterval = 12
        public var tempCriticalC: Double = 100
        public var tempCriticalRecoverC: Double = 92
        public var tempCriticalDuration: TimeInterval = 10
        public var fairThermalDuration: TimeInterval = 20
        public var seriousThermalCriticalDuration: TimeInterval = 15

        public var diskAttentionBytes: UInt64 = 15 * 1024 * 1024 * 1024 // 15 GB
        public var diskCriticalBytes: UInt64 = 5 * 1024 * 1024 * 1024   // 5 GB

        public var batteryAttentionPercent: Int = 15
        public var batteryCriticalPercent: Int = 7

        public init() {}
    }

    private struct SustainedCondition: Sendable {
        var active = false
        var elapsed: TimeInterval = 0

        mutating func update(
            trigger: Bool,
            recover: Bool,
            requiredDuration: TimeInterval,
            dt: TimeInterval
        ) -> Bool {
            if active {
                if recover {
                    active = false
                    elapsed = 0
                }
            } else if trigger {
                elapsed += max(0, dt)
                if elapsed >= requiredDuration {
                    active = true
                }
            } else {
                elapsed = max(0, elapsed - dt)
            }
            return active
        }
    }

    public let config: Config
    private var cpuAttention = SustainedCondition()
    private var cpuCritical = SustainedCondition()
    private var gpuAttention = SustainedCondition()
    private var tempAttention = SustainedCondition()
    private var tempCritical = SustainedCondition()
    private var fairThermal = SustainedCondition()
    private var seriousThermal = SustainedCondition()

    public init(config: Config = Config()) {
        self.config = config
    }

    public mutating func evaluate(
        _ snapshot: TelemetrySnapshot,
        deltaTime dt: TimeInterval,
        useFahrenheit: Bool = false
    ) -> HealthReport {
        var issues: [HealthIssue] = []
        var domainLevels: [MetricDomain: HealthLevel] = [:]

        // 1. Thermal (highest user impact: throttling / heat)
        if let issue = evaluateThermal(snapshot.thermal, dt: dt, useFahrenheit: useFahrenheit) {
            issues.append(issue)
            domainLevels[.thermal] = issue.level
        }

        // 2. Memory (uses macOS kernel pressure + swap, never panics over benign cached RAM)
        if let issue = evaluateMemory(snapshot.memory, topMemory: snapshot.topMemoryProcesses.first) {
            issues.append(issue)
            domainLevels[.memory] = issue.level
        }

        // 3. Storage
        if let issue = evaluateStorage(snapshot.storage) {
            issues.append(issue)
            domainLevels[.storage] = issue.level
        }

        // 4. Battery (only when discharging)
        if let battery = snapshot.battery, let issue = evaluateBattery(battery) {
            issues.append(issue)
            domainLevels[.battery] = issue.level
        }

        // 5. CPU (sustained load with hysteresis)
        if let issue = evaluateCPU(snapshot.cpu, topCPU: snapshot.topCPUProcesses.first, dt: dt) {
            issues.append(issue)
            domainLevels[.cpu] = issue.level
        }

        // 6. GPU (sustained heavy utilization)
        if let issue = evaluateGPU(snapshot.gpu, dt: dt) {
            issues.append(issue)
            domainLevels[.gpu] = issue.level
        }

        // Sort: Critical before Attention, preserving domain priority above.
        issues.sort { lhs, rhs in
            if lhs.level != rhs.level { return lhs.level > rhs.level }
            return domainPriority(lhs.domain) < domainPriority(rhs.domain)
        }

        guard let primary = issues.first else {
            return HealthReport(
                level: .ok,
                issues: [],
                headline: "All systems nominal",
                summary: healthySummary(for: snapshot, useFahrenheit: useFahrenheit),
                menuBarTag: nil,
                domainLevels: domainLevels
            )
        }

        return HealthReport(
            level: primary.level,
            issues: issues,
            headline: primary.headline,
            summary: primary.detail,
            menuBarTag: primary.shortTag,
            domainLevels: domainLevels
        )
    }

    private mutating func evaluateThermal(
        _ thermal: ThermalSample,
        dt: TimeInterval,
        useFahrenheit: Bool
    ) -> HealthIssue? {
        let peak = thermal.peakTemperatureC
        let isTempCrit = tempCritical.update(
            trigger: (peak ?? 0) >= config.tempCriticalC,
            recover: (peak ?? 0) <= config.tempCriticalRecoverC,
            requiredDuration: config.tempCriticalDuration,
            dt: dt
        )
        let isTempWarn = tempAttention.update(
            trigger: (peak ?? 0) >= config.tempAttentionC,
            recover: (peak ?? 0) <= config.tempAttentionRecoverC,
            requiredDuration: config.tempAttentionDuration,
            dt: dt
        )
        let isSeriousSustained = seriousThermal.update(
            trigger: thermal.state >= .serious,
            recover: thermal.state < .serious,
            requiredDuration: config.seriousThermalCriticalDuration,
            dt: dt
        )
        let isFairSustained = fairThermal.update(
            trigger: thermal.state >= .fair,
            recover: thermal.state == .nominal,
            requiredDuration: config.fairThermalDuration,
            dt: dt
        )

        var metaParts: [String] = []
        if let peak { metaParts.append(StatuFormat.temperature(peak, useFahrenheit: useFahrenheit)) }
        if thermal.maxFanRPM > 0 { metaParts.append("\(thermal.maxFanRPM) RPM") }
        let meta = metaParts.isEmpty ? "" : " (\(metaParts.joined(separator: " · ")))"

        if thermal.state == .critical || isSeriousSustained || isTempCrit {
            return HealthIssue(
                domain: .thermal,
                level: .critical,
                shortTag: "Hot",
                headline: "Thermal throttling active",
                detail: "System is running very hot\(meta) — performance may be reduced"
            )
        }
        if thermal.state == .serious || isTempWarn || isFairSustained {
            return HealthIssue(
                domain: .thermal,
                level: .attention,
                shortTag: "Warm",
                headline: "Mac is running warm",
                detail: "Elevated thermal load\(meta)"
            )
        }
        return nil
    }

    private func evaluateMemory(_ mem: MemorySample, topMemory: ProcessUsage?) -> HealthIssue? {
        guard mem.totalBytes > 0 else { return nil }
        let compressedRatio = Double(mem.compressedBytes) / Double(mem.totalBytes)
        let culprit = topMemory.map { " — \($0.name) using \(StatuFormat.bytes($0.memoryBytes))" } ?? ""

        if mem.pressure == .critical || mem.swapUsedBytes >= config.swapCriticalBytes {
            return HealthIssue(
                domain: .memory,
                level: .critical,
                shortTag: "Memory",
                headline: "Critical memory pressure",
                detail: "Swap at \(StatuFormat.bytes(mem.swapUsedBytes))\(culprit)"
            )
        }
        if mem.pressure == .warning || (mem.swapUsedBytes >= config.swapAttentionBytes && compressedRatio >= 0.25) {
            return HealthIssue(
                domain: .memory,
                level: .attention,
                shortTag: "Memory",
                headline: "Memory pressure is rising",
                detail: "Swap \(StatuFormat.bytes(mem.swapUsedBytes)) · Compressed \(StatuFormat.bytes(mem.compressedBytes))\(culprit)"
            )
        }
        return nil
    }

    private func evaluateStorage(_ storage: StorageSample) -> HealthIssue? {
        guard storage.totalBytes > 0 else { return nil }
        let availStr = StatuFormat.bytes(storage.availableBytes)
        let compactAvail = StatuFormat.compactBytes(storage.availableBytes)

        if storage.availableBytes < config.diskCriticalBytes {
            return HealthIssue(
                domain: .storage,
                level: .critical,
                shortTag: "Disk \(compactAvail)",
                headline: "Storage critically low",
                detail: "Only \(availStr) free — macOS needs headroom for swap and stability"
            )
        }
        if storage.availableBytes < config.diskAttentionBytes
            || (storage.freeRatio < 0.08 && storage.availableBytes < 30 * 1024 * 1024 * 1024)
        {
            return HealthIssue(
                domain: .storage,
                level: .attention,
                shortTag: "Disk \(compactAvail)",
                headline: "Storage is getting tight",
                detail: "\(availStr) available (\(StatuFormat.percent(storage.usedRatio)) used)"
            )
        }
        return nil
    }

    private func evaluateBattery(_ battery: BatterySample) -> HealthIssue? {
        guard !battery.isPluggedIn else { return nil }
        let eta = battery.timeRemainingMinutes.map { " (~\(StatuFormat.durationMinutes($0)))" } ?? ""

        if battery.percent <= config.batteryCriticalPercent {
            return HealthIssue(
                domain: .battery,
                level: .critical,
                shortTag: "Bat \(battery.percent)%",
                headline: "Battery critically low",
                detail: "\(battery.percent)% remaining\(eta) — connect power now"
            )
        }
        if battery.percent <= config.batteryAttentionPercent {
            return HealthIssue(
                domain: .battery,
                level: .attention,
                shortTag: "Bat \(battery.percent)%",
                headline: "Battery running low",
                detail: "\(battery.percent)% remaining\(eta) — plug in soon"
            )
        }
        return nil
    }

    private mutating func evaluateCPU(
        _ cpu: CPUSample,
        topCPU: ProcessUsage?,
        dt: TimeInterval
    ) -> HealthIssue? {
        let crit = cpuCritical.update(
            trigger: cpu.total >= config.cpuCriticalThreshold,
            recover: cpu.total <= config.cpuCriticalRecover,
            requiredDuration: config.cpuCriticalDuration,
            dt: dt
        )
        let warn = cpuAttention.update(
            trigger: cpu.total >= config.cpuAttentionThreshold,
            recover: cpu.total <= config.cpuAttentionRecover,
            requiredDuration: config.cpuAttentionDuration,
            dt: dt
        )

        let pct = StatuFormat.percent(cpu.total)
        let culprit = topCPU.map { " — \($0.name) at \(Int($0.cpuPercent.rounded()))%" } ?? ""

        if crit {
            return HealthIssue(
                domain: .cpu,
                level: .critical,
                shortTag: "CPU \(pct)",
                headline: "CPU is saturated",
                detail: "Sustained \(pct) utilization\(culprit)"
            )
        }
        if warn {
            return HealthIssue(
                domain: .cpu,
                level: .attention,
                shortTag: "CPU \(pct)",
                headline: "CPU is working hard",
                detail: "Sustained \(pct) utilization\(culprit)"
            )
        }
        return nil
    }

    private mutating func evaluateGPU(_ gpu: GPUSample, dt: TimeInterval) -> HealthIssue? {
        let warn = gpuAttention.update(
            trigger: gpu.utilization >= config.gpuAttentionThreshold,
            recover: gpu.utilization <= config.gpuAttentionRecover,
            requiredDuration: config.gpuAttentionDuration,
            dt: dt
        )
        guard warn else { return nil }
        let pct = StatuFormat.percent(gpu.utilization)
        return HealthIssue(
            domain: .gpu,
            level: .attention,
            shortTag: "GPU \(pct)",
            headline: "Heavy GPU workload",
            detail: "Sustained \(pct) GPU utilization"
        )
    }

    private func healthySummary(for snapshot: TelemetrySnapshot, useFahrenheit: Bool) -> String {
        let loadWord: String = switch snapshot.cpu.total {
        case ..<0.25: "Quiet CPU"
        case ..<0.60: "Active CPU"
        default: "Busy CPU"
        }

        var parts = [loadWord, "Normal memory"]
        if let temp = snapshot.thermal.cpuTemperatureC {
            parts.append(StatuFormat.temperature(temp, useFahrenheit: useFahrenheit))
        } else {
            parts.append(snapshot.thermal.state.label)
        }
        if let watts = snapshot.thermal.systemPowerWatts {
            parts.append(StatuFormat.watts(watts))
        }
        return parts.joined(separator: " · ")
    }

    private func domainPriority(_ domain: MetricDomain) -> Int {
        switch domain {
        case .thermal: 0
        case .memory: 1
        case .storage: 2
        case .battery: 3
        case .cpu: 4
        case .gpu: 5
        case .network: 6
        }
    }
}
