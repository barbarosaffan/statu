import Foundation
import Network
import Observation

public struct TelemetryHistories: Sendable, Equatable {
    public let cpu: [Double]
    public let memory: [Double]
    public let gpu: [Double]
    public let diskIO: [Double]
    public let networkDown: [Double]

    public static let empty = TelemetryHistories(cpu: [], memory: [], gpu: [], diskIO: [], networkDown: [])
}

public enum MenuBarUpdateScope: Sendable, Equatable {
    /// Only health level and alert tag are rendered in the menu bar (Minimal / Adaptive).
    case healthOnly
    /// Health level, alert tag, CPU %, and Memory % are rendered (Vitals).
    case vitals
    /// Health level, alert tag, CPU %, Memory %, and network download rate are rendered (Full).
    case full
}

/// Runs all hardware sampling on a single `.utility` serial queue with adaptive cadence
/// (3.0s + 500ms leeway when closed, 1.5s when popover open) to keep CPU and wakeups near zero.
private final class TelemetryWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.statu.telemetry", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let pathMonitor = NWPathMonitor()

    private let cpuCollector = CPUCollector()
    private let gpuCollector = GPUCollector()
    private let storageCollector = StorageCollector()
    private let networkCollector = NetworkCollector()
    private let processCollector = ProcessCollector()
    private let selfFootprintCollector = SelfFootprintCollector()
    private lazy var smcReader = SMCReader()
    private var healthEngine = HealthEngine()

    private var cpuRing = RingBuffer<Double>(capacity: 40)
    private var memRing = RingBuffer<Double>(capacity: 40)
    private var gpuRing = RingBuffer<Double>(capacity: 40)
    private var diskRing = RingBuffer<Double>(capacity: 40)
    private var netRing = RingBuffer<Double>(capacity: 40)

    private var isLive = false
    private var isPaused = false
    private var useFahrenheit = false
    private var menuBarScope: MenuBarUpdateScope = .healthOnly
    private var tickCount = 0
    private var lastTickInstant: ContinuousClock.Instant?

    // Cached slow-changing readings so background ticks don't hit IOKit unnecessarily.
    private var cachedBattery: BatterySample?
    private var cachedSMC: SMCSample = .empty
    private var cachedStorage: StorageSample = StorageSample()
    private var cachedTopCPU: [ProcessUsage] = []
    private var cachedTopMem: [ProcessUsage] = []

    // Event-driven network path state from NWPathMonitor.
    private var netConnected = true
    private var netKind: NetworkInterfaceKind = .other
    private var netPrimaryInterface: String?

    private var latestSnapshot = TelemetrySnapshot()
    private var latestHealth: HealthReport = .initial
    private var lastBroadcastMenuSignature: MenuSignature?

    private struct MenuSignature: Equatable {
        let level: HealthLevel
        let tag: String?
        let cpuPct: Int?
        let memPct: Int?
        let netBucket: Int?
    }

    private let onUpdate: @Sendable (TelemetrySnapshot, HealthReport, TelemetryHistories, Bool) -> Void

    init(onUpdate: @escaping @Sendable (TelemetrySnapshot, HealthReport, TelemetryHistories, Bool) -> Void) {
        self.onUpdate = onUpdate
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.startPathMonitor()
            // Warm up CPU tick baseline immediately, then take initial full reading after 250ms.
            _ = self.cpuCollector.sample()
            self.cachedBattery = BatteryCollector.sample()
            self.cachedStorage = self.storageCollector.sample(forceCapacityRefresh: true)
            self.cachedSMC = self.smcReader.read(includeTempsAndFans: true)
            self.scheduleTimer(live: false, fireImmediately: false)
            self.queue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
                self?.performTick(forceAll: true)
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            self.timer = nil
            self.pathMonitor.cancel()
        }
    }

    func setLiveMode(_ live: Bool) {
        queue.async { [weak self] in
            guard let self, self.isLive != live else { return }
            self.isLive = live
            if live {
                // Immediately deliver cached state + histories so the popover renders filled sparklines on frame 1.
                self.emit(forceUIUpdate: true)
                // Prime process CPU baseline immediately, then take a fast follow-up sample at 350ms so Top CPU appears instantly.
                _ = self.processCollector.sample(limit: 5)
                self.scheduleTimer(live: true, fireImmediately: false)
                self.queue.asyncAfter(deadline: .now() + .milliseconds(350)) { [weak self] in
                    guard let self, self.isLive else { return }
                    self.performTick(forceAll: false)
                }
            } else {
                self.processCollector.reset()
                self.scheduleTimer(live: false, fireImmediately: false)
            }
        }
    }

    func setPaused(_ paused: Bool) {
        queue.async { [weak self] in
            guard let self, self.isPaused != paused else { return }
            self.isPaused = paused
            if paused {
                self.timer?.cancel()
                self.timer = nil
            } else {
                self.lastTickInstant = ContinuousClock.now
                self.scheduleTimer(live: self.isLive, fireImmediately: true)
            }
        }
    }

    func setUseFahrenheit(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, self.useFahrenheit != enabled else { return }
            self.useFahrenheit = enabled
            self.latestHealth = self.healthEngine.evaluate(
                self.latestSnapshot,
                deltaTime: 0,
                useFahrenheit: enabled
            )
            self.emit(forceUIUpdate: self.isLive)
        }
    }

    func setMenuBarUpdateScope(_ scope: MenuBarUpdateScope) {
        queue.async { [weak self] in
            guard let self, self.menuBarScope != scope else { return }
            self.menuBarScope = scope
            self.lastBroadcastMenuSignature = nil
            if self.tickCount > 0 {
                self.emit(forceUIUpdate: self.isLive)
            }
        }
    }

    func triggerImmediateSample() {
        queue.async { [weak self] in
            self?.performTick(forceAll: false)
        }
    }

    private func startPathMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.netConnected = (path.status == .satisfied)
            if !self.netConnected {
                self.netKind = .offline
                self.netPrimaryInterface = nil
            } else if path.usesInterfaceType(.wiredEthernet) {
                self.netKind = .wired
                self.netPrimaryInterface = path.availableInterfaces.first(where: { $0.type == .wiredEthernet })?.name
            } else if path.usesInterfaceType(.wifi) {
                self.netKind = .wifi
                self.netPrimaryInterface = path.availableInterfaces.first(where: { $0.type == .wifi })?.name
            } else if path.usesInterfaceType(.cellular) {
                self.netKind = .cellular
                self.netPrimaryInterface = path.availableInterfaces.first(where: { $0.type == .cellular })?.name
            } else {
                self.netKind = .other
                self.netPrimaryInterface = path.availableInterfaces.first?.name
            }
        }
        pathMonitor.start(queue: queue)
    }

    private func scheduleTimer(live: Bool, fireImmediately: Bool) {
        timer?.cancel()
        guard !isPaused else { return }

        let interval: DispatchTimeInterval = live ? .milliseconds(1500) : .milliseconds(3000)
        // Generous leeway in background lets macOS coalesce timer wakeups to save battery.
        let leeway: DispatchTimeInterval = live ? .milliseconds(150) : .milliseconds(500)

        let t = DispatchSource.makeTimerSource(flags: [], queue: queue)
        t.schedule(
            deadline: fireImmediately ? .now() : .now() + interval,
            repeating: interval,
            leeway: leeway
        )
        t.setEventHandler { [weak self] in
            self?.performTick(forceAll: false)
        }
        timer = t
        t.resume()
    }

    private func performTick(forceAll: Bool) {
        guard !isPaused else { return }
        tickCount += 1

        let now = ContinuousClock.now
        let dt = lastTickInstant.map { secondsBetween($0, now) } ?? (isLive ? 1.5 : 3.0)
        lastTickInstant = now

        // Fast kernel metrics (always sampled, ~150 microseconds total).
        let cpu = cpuCollector.sample()
        let memory = MemoryCollector.sample()
        let gpu = gpuCollector.sample()
        let network = networkCollector.sample(
            isConnected: netConnected,
            interfaceKind: netKind,
            primaryInterface: netPrimaryInterface
        )

        // Medium-cadence metrics: every tick when live, every 2nd tick (6s) in background.
        if isLive || forceAll || tickCount % 2 == 0 {
            cachedStorage = storageCollector.sample(forceCapacityRefresh: forceAll)
            cachedSMC = smcReader.read(includeTempsAndFans: isLive || forceAll || tickCount % 2 == 0)
        }

        // Refresh power with the dashboard, every 15s in the background.
        if isLive || forceAll || tickCount % 5 == 0 {
            cachedBattery = BatteryCollector.sample()
        }

        // Processes: NEVER scanned in healthy background mode! Only when popover is open or diagnosing an issue.
        let shouldScanProcesses = isLive || (latestHealth.level != .ok && tickCount % 2 == 0)
        if shouldScanProcesses {
            let (topCPU, topMem) = processCollector.sample(limit: 5)
            cachedTopCPU = topCPU
            cachedTopMem = topMem
        } else if !cachedTopCPU.isEmpty || !cachedTopMem.isEmpty {
            cachedTopCPU = []
            cachedTopMem = []
        }

        let thermalLevel = ThermalLevel(rawValue: ProcessInfo.processInfo.thermalState.rawValue) ?? .nominal
        let thermal = ThermalSample(
            state: thermalLevel,
            cpuTemperatureC: cachedSMC.cpuTemperatureC,
            gpuTemperatureC: cachedSMC.gpuTemperatureC,
            fanRPMs: cachedSMC.fanRPMs,
            systemPowerWatts: cachedSMC.systemPowerWatts ?? cachedBattery?.systemPowerWatts
        )

        // Self footprint only needs sampling when popover is open (or first tick).
        let selfFootprint = (isLive || forceAll) ? selfFootprintCollector.sample() : latestSnapshot.selfFootprint

        let snapshot = TelemetrySnapshot(
            timestamp: .now,
            uptimeSeconds: ProcessInfo.processInfo.systemUptime,
            machineName: SystemIdentity.machineName,
            cpu: cpu,
            memory: memory,
            gpu: gpu,
            thermal: thermal,
            storage: cachedStorage,
            network: network,
            battery: cachedBattery,
            topCPUProcesses: cachedTopCPU,
            topMemoryProcesses: cachedTopMem,
            selfFootprint: selfFootprint
        )

        let health = healthEngine.evaluate(snapshot, deltaTime: dt, useFahrenheit: useFahrenheit)

        // If health just escalated while in background, grab processes on the very next cycle (or immediately).
        var finalSnapshot = snapshot
        var finalHealth = health
        if !isLive && latestHealth.level == .ok && health.level != .ok {
            let (topCPU, topMem) = processCollector.sample(limit: 5)
            cachedTopCPU = topCPU
            cachedTopMem = topMem
            finalSnapshot = TelemetrySnapshot(
                timestamp: snapshot.timestamp,
                uptimeSeconds: snapshot.uptimeSeconds,
                machineName: snapshot.machineName,
                cpu: snapshot.cpu,
                memory: snapshot.memory,
                gpu: snapshot.gpu,
                thermal: snapshot.thermal,
                storage: snapshot.storage,
                network: snapshot.network,
                battery: snapshot.battery,
                topCPUProcesses: topCPU,
                topMemoryProcesses: topMem,
                selfFootprint: snapshot.selfFootprint
            )
            finalHealth = healthEngine.evaluate(finalSnapshot, deltaTime: 0, useFahrenheit: useFahrenheit)
        }

        cpuRing.append(finalSnapshot.cpu.total)
        memRing.append(finalSnapshot.memory.usedRatio)
        gpuRing.append(finalSnapshot.gpu.utilization)
        // Normalize disk throughput onto 0...1 scale (soft cap 200 MB/s for clean sparkline).
        let totalDiskRate = finalSnapshot.storage.readBytesPerSec + finalSnapshot.storage.writeBytesPerSec
        diskRing.append(min(1, totalDiskRate / (200 * 1024 * 1024)))
        netRing.append(min(1, finalSnapshot.network.downloadBytesPerSec / (50 * 1024 * 1024)))

        latestSnapshot = finalSnapshot
        latestHealth = finalHealth

        emit(forceUIUpdate: isLive || forceAll)
    }

    private func emit(forceUIUpdate: Bool) {
        let sig: MenuSignature
        switch menuBarScope {
        case .healthOnly:
            sig = MenuSignature(
                level: latestHealth.level,
                tag: latestHealth.menuBarTag,
                cpuPct: nil,
                memPct: nil,
                netBucket: nil
            )
        case .vitals:
            sig = MenuSignature(
                level: latestHealth.level,
                tag: latestHealth.menuBarTag,
                cpuPct: Int((latestSnapshot.cpu.total * 100).rounded()),
                memPct: Int((latestSnapshot.memory.usedRatio * 100).rounded()),
                netBucket: nil
            )
        case .full:
            sig = MenuSignature(
                level: latestHealth.level,
                tag: latestHealth.menuBarTag,
                cpuPct: Int((latestSnapshot.cpu.total * 100).rounded()),
                memPct: Int((latestSnapshot.memory.usedRatio * 100).rounded()),
                netBucket: Int(latestSnapshot.network.downloadBytesPerSec / 10_240) // 10 KB/s buckets
            )
        }
        let menuChanged = sig != lastBroadcastMenuSignature
        if forceUIUpdate || menuChanged {
            lastBroadcastMenuSignature = sig
            let histories = forceUIUpdate
                ? TelemetryHistories(
                    cpu: cpuRing.values,
                    memory: memRing.values,
                    gpu: gpuRing.values,
                    diskIO: diskRing.values,
                    networkDown: netRing.values
                )
                : .empty
            onUpdate(latestSnapshot, latestHealth, histories, forceUIUpdate)
        }
    }
}

/// MainActor-observable store for the UI and Menu Bar controller.
@MainActor
@Observable
public final class SystemMonitor {
    public private(set) var snapshot = TelemetrySnapshot()
    public private(set) var health: HealthReport = .initial
    public private(set) var histories: TelemetryHistories = .empty
    public private(set) var isLiveMode = false

    @ObservationIgnored
    private var latestBackgroundSnapshot = TelemetrySnapshot()

    @ObservationIgnored
    private var latestBackgroundHealth: HealthReport = .initial

    @ObservationIgnored
    public var onStatusUpdate: ((HealthReport, TelemetrySnapshot) -> Void)?

    @ObservationIgnored
    private var worker: TelemetryWorker?

    @ObservationIgnored
    private var thermalObserver: NSObjectProtocol?

    public init() {
        let worker = TelemetryWorker { [weak self] snap, report, hist, isFullUI in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.latestBackgroundSnapshot = snap
                self.latestBackgroundHealth = report
                if isFullUI {
                    self.snapshot = snap
                    self.health = report
                    self.histories = hist
                }
                self.onStatusUpdate?(report, snap)
            }
        }
        self.worker = worker

        self.thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak worker] _ in
            worker?.triggerImmediateSample()
        }
    }

    isolated deinit {
        if let observer = thermalObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        worker?.stop()
    }

    public func start() {
        worker?.start()
    }

    public func stop() {
        worker?.stop()
    }

    public func setLiveMode(_ live: Bool) {
        isLiveMode = live
        if live && latestBackgroundSnapshot.memory.totalBytes > 0 {
            snapshot = latestBackgroundSnapshot
            health = latestBackgroundHealth
        }
        worker?.setLiveMode(live)
    }

    public func setUseFahrenheit(_ enabled: Bool) {
        worker?.setUseFahrenheit(enabled)
    }

    public func setMenuBarUpdateScope(_ scope: MenuBarUpdateScope) {
        worker?.setMenuBarUpdateScope(scope)
    }

    public func pauseForSleep() {
        worker?.setPaused(true)
    }

    public func resumeFromWake() {
        worker?.setPaused(false)
    }
}
