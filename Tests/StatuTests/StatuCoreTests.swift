import Foundation
@testable import StatuCore
import Testing

@Suite("StatuCore")
struct StatuCoreTests {
    // MARK: - RingBuffer

    @Test("RingBuffer preserves chronological order across wrap-around")
    func ringBufferWrapAround() {
        var ring = RingBuffer<Int>(capacity: 3)
        #expect(ring.isEmpty)

        ring.append(1)
        ring.append(2)
        #expect(ring.values == [1, 2])

        ring.append(3)
        ring.append(4)
        ring.append(5)
        #expect(ring.count == 3)
        #expect(ring.values == [3, 4, 5])
    }

    // MARK: - Formatting

    @Test("Formatters produce clean human-readable output")
    func formattingBasics() {
        #expect(StatuFormat.bytes(0) == "0 B")
        #expect(StatuFormat.bytes(1024) == "1.0 KB")
        #expect(StatuFormat.bytes(16 * 1024 * 1024 * 1024, decimals: 0) == "16 GB")
        #expect(StatuFormat.compactBytes(4 * 1024 * 1024 * 1024) == "4.0G")
        #expect(StatuFormat.percent(0.846) == "85%")
        #expect(StatuFormat.temperature(50, useFahrenheit: false) == "50°C")
        #expect(StatuFormat.temperature(50, useFahrenheit: true) == "122°F")
        #expect(StatuFormat.uptime(3 * 86_400 + 4 * 3_600) == "3d 4h")
        #expect(StatuFormat.durationMinutes(135) == "2h 15m")
    }

    // MARK: - HealthEngine

    private func makeHealthySnapshot(
        cpu: Double = 0.15,
        memUsedRatio: Double = 0.65,
        memPressure: MemoryPressureLevel = .normal,
        swapGB: UInt64 = 0,
        thermalState: ThermalLevel = .nominal,
        cpuTemp: Double? = 54,
        diskAvailGB: UInt64 = 200,
        battery: BatterySample? = BatterySample(percent: 80, isPluggedIn: true, isCharging: false, isCharged: false),
        topCPU: [ProcessUsage] = [],
        topMem: [ProcessUsage] = []
    ) -> TelemetrySnapshot {
        let totalMem: UInt64 = 32 * 1024 * 1024 * 1024
        let usedMem = UInt64(Double(totalMem) * memUsedRatio)
        let totalDisk: UInt64 = 1000 * 1024 * 1024 * 1024
        let availDisk = diskAvailGB * 1024 * 1024 * 1024
        return TelemetrySnapshot(
            cpu: CPUSample(total: cpu, user: cpu * 0.7, system: cpu * 0.3, idle: 1 - cpu),
            memory: MemorySample(
                totalBytes: totalMem,
                usedBytes: usedMem,
                appBytes: usedMem / 2,
                wiredBytes: usedMem / 4,
                compressedBytes: usedMem / 4,
                freeBytes: totalMem - usedMem,
                swapUsedBytes: swapGB * 1024 * 1024 * 1024,
                pressure: memPressure
            ),
            gpu: GPUSample(utilization: 0.12),
            thermal: ThermalSample(state: thermalState, cpuTemperatureC: cpuTemp),
            storage: StorageSample(totalBytes: totalDisk, availableBytes: availDisk, usedBytes: totalDisk - availDisk),
            network: NetworkSample(isConnected: true, interfaceKind: .wifi),
            battery: battery,
            topCPUProcesses: topCPU,
            topMemoryProcesses: topMem
        )
    }

    @Test("Healthy system with high cached RAM but normal memory pressure stays OK")
    func normalMemoryPressureIgnoresHighRamPercent() {
        var engine = HealthEngine()
        let snap = makeHealthySnapshot(memUsedRatio: 0.88, memPressure: .normal, swapGB: 0)
        let report = engine.evaluate(snap, deltaTime: 3)

        #expect(report.level == .ok)
        #expect(report.menuBarTag == nil)
        #expect(report.issues.isEmpty)
    }

    @Test("Brief CPU spikes do not trigger false alarms; sustained load escalates and recovers with hysteresis")
    func cpuHysteresis() {
        var engine = HealthEngine()
        let hog = ProcessUsage(pid: 42, name: "swift-frontend", cpuPercent: 340, memoryBytes: 1_000_000_000)

        // 3s spike at 96% -> still OK
        var report = engine.evaluate(makeHealthySnapshot(cpu: 0.96, topCPU: [hog]), deltaTime: 3)
        #expect(report.level == .ok)

        // Sustained >82% for 10s total -> Attention
        report = engine.evaluate(makeHealthySnapshot(cpu: 0.88, topCPU: [hog]), deltaTime: 7)
        #expect(report.level == .attention)
        #expect(report.menuBarTag == "CPU 88%")
        #expect(report.summary.contains("swift-frontend"))

        // Dipping to 76% stays in Attention (above recover threshold 72%)
        report = engine.evaluate(makeHealthySnapshot(cpu: 0.76, topCPU: [hog]), deltaTime: 3)
        #expect(report.level == .attention)

        // Dropping to 65% recovers cleanly to OK
        report = engine.evaluate(makeHealthySnapshot(cpu: 0.65), deltaTime: 3)
        #expect(report.level == .ok)
        #expect(report.menuBarTag == nil)
    }

    @Test("Critical memory pressure and low disk escalate immediately with prioritized tags")
    func memoryAndStorageEscalation() {
        var engine = HealthEngine()
        let memHog = ProcessUsage(pid: 99, name: "Xcode", cpuPercent: 12, memoryBytes: 12 * 1024 * 1024 * 1024)
        let snap = makeHealthySnapshot(
            memPressure: .critical,
            swapGB: 8,
            diskAvailGB: 4,
            topMem: [memHog]
        )
        let report = engine.evaluate(snap, deltaTime: 3)

        #expect(report.level == .critical)
        #expect(report.issues.count == 2)
        // Memory takes priority over Storage when both are critical
        #expect(report.menuBarTag == "Memory")
        #expect(report.summary.contains("Xcode"))
        #expect(report.level(for: .storage) == .critical)
    }

    @Test("Low battery alerts only when discharging")
    func batteryAlertRules() {
        var engine = HealthEngine()
        let pluggedLow = BatterySample(percent: 5, isPluggedIn: true, isCharging: true, isCharged: false)
        #expect(engine.evaluate(makeHealthySnapshot(battery: pluggedLow), deltaTime: 3).level == .ok)

        let dischargingLow = BatterySample(percent: 6, isPluggedIn: false, isCharging: false, isCharged: false, timeRemainingMinutes: 15)
        let report = engine.evaluate(makeHealthySnapshot(battery: dischargingLow), deltaTime: 3)
        #expect(report.level == .critical)
        #expect(report.menuBarTag == "Bat 6%")
    }

    @Test("Thermal critical overrides CPU attention")
    func priorityOrdering() {
        var engine = HealthEngine()
        let snap = makeHealthySnapshot(cpu: 0.90, thermalState: .critical, cpuTemp: 102)
        // Advance 12s so CPU attention activates too
        _ = engine.evaluate(snap, deltaTime: 6)
        let report = engine.evaluate(snap, deltaTime: 6)

        #expect(report.level == .critical)
        #expect(report.menuBarTag == "Hot")
        #expect(report.level(for: .thermal) == .critical)
        #expect(report.level(for: .cpu) == .attention)
    }

    // MARK: - Live macOS 27 Hardware Smoke Test

    @Test("Live SystemMonitor collects real telemetry on macOS 27")
    @MainActor
    func liveMonitorSmokeTest() async throws {
        let monitor = SystemMonitor()
        monitor.start()
        monitor.setLiveMode(true)

        // Wait briefly for initial 250ms warmup + first full sample
        try await Task.sleep(for: .milliseconds(700))

        #expect(monitor.snapshot.memory.totalBytes > 0)
        #expect(monitor.snapshot.cpu.logicalCoreCount > 0)
        #expect(monitor.snapshot.storage.totalBytes > 0)
        #expect(monitor.snapshot.selfFootprint.memoryBytes > 0)
        #expect(!monitor.histories.cpu.isEmpty)

        monitor.stop()
    }

    @Test("RingBuffer handles exact-capacity fill without reordering")
    func ringBufferExactCapacity() {
        var ring = RingBuffer<Int>(capacity: 4)
        for i in 1...4 { ring.append(i) }
        #expect(ring.count == 4)
        #expect(ring.values == [1, 2, 3, 4])
        ring.append(5)
        #expect(ring.values == [2, 3, 4, 5])
    }

    @Test("ProcessCollector returns bounded, descending top-K processes with resolved names")
    func processCollectorTopK() {
        let collector = ProcessCollector()
        // Prime baseline then sample again
        _ = collector.sample(limit: 5)
        let (topCPU, topMem) = collector.sample(limit: 5)

        #expect(topCPU.count <= 5)
        #expect(topMem.count <= 5)
        #expect(!topMem.isEmpty)

        if topCPU.count > 1 {
            for i in 1..<topCPU.count {
                #expect(topCPU[i - 1].cpuPercent >= topCPU[i].cpuPercent)
            }
        }
        if topMem.count > 1 {
            for i in 1..<topMem.count {
                #expect(topMem[i - 1].memoryBytes >= topMem[i].memoryBytes)
            }
        }
        for proc in topMem {
            #expect(!proc.name.isEmpty)
        }
    }

    @Test("Cached GPUCollector returns consistent readings across repeated ticks")
    func gpuCollectorCachedSample() {
        let collector = GPUCollector()
        let first = collector.sample()
        let second = collector.sample()

        #expect(first.utilization >= 0 && first.utilization <= 1)
        #expect(second.utilization >= 0 && second.utilization <= 1)
        #expect(!second.name.isEmpty)
    }

    @Test("NetworkCollector samples physical interfaces without invalid IP strings")
    func networkCollectorSample() {
        let collector = NetworkCollector()
        let sample = collector.sample(isConnected: true, interfaceKind: .wifi, primaryInterface: "en0")
        #expect(sample.downloadBytesPerSec >= 0)
        #expect(sample.uploadBytesPerSec >= 0)
        if let ip = sample.localIP {
            #expect(ip.split(separator: ".").count == 4)
        }
    }
}

@Suite("Battery power")
struct BatteryPowerTests {
    @Test func charging() {
        let sample = BatteryCollector.parse([
            "ExternalConnected": true, "IsCharging": true,
            "PowerTelemetryData": ["SystemLoad": 17500, "SystemPowerIn": 60200, "BatteryPower": 41000]
        ])
        #expect(sample.systemPowerWatts == 17.5)
        #expect(sample.inputPowerWatts == 60.2)
        #expect(sample.chargingPowerWatts == 41)
    }

    @Test func onHoldAndUnplugged() {
        var properties: [String: Any] = [
            "ExternalConnected": true, "IsCharging": false,
            "PowerTelemetryData": ["SystemPowerIn": 17500, "BatteryPower": 12000]
        ]
        let held = BatteryCollector.parse(properties)
        #expect(held.inputPowerWatts == 17.5)
        #expect(held.systemPowerWatts == nil)
        #expect(held.chargingPowerWatts == 0)
        properties["ExternalConnected"] = false
        let unplugged = BatteryCollector.parse(properties)
        #expect(unplugged.inputPowerWatts == nil)
        #expect(unplugged.chargingPowerWatts == nil)
    }

    @Test func fallbackAndMissingReadings() {
        var properties: [String: Any] = [
            "ExternalConnected": true, "IsCharging": true, "AdapterDetails": ["Watts": 100],
            "Voltage": 12000, "InstantAmperage": 2500
        ]
        let sample = BatteryCollector.parse(properties)
        #expect(sample.chargingPowerWatts == 30)
        #expect(sample.inputPowerWatts == nil)
        properties["InstantAmperage"] = UInt64.max
        #expect(BatteryCollector.parse(properties).chargingPowerWatts == nil)
    }
}
