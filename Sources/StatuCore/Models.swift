import Foundation

public enum HealthLevel: Int, Comparable, Sendable, CaseIterable, Codable {
    case ok = 0
    case attention = 1
    case critical = 2

    public static func < (lhs: HealthLevel, rhs: HealthLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .ok: "OK"
        case .attention: "Attention"
        case .critical: "Critical"
        }
    }
}

public enum MetricDomain: String, Sendable, CaseIterable, Identifiable, Codable {
    case cpu
    case memory
    case gpu
    case thermal
    case storage
    case battery
    case network

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .gpu: "GPU"
        case .thermal: "Thermal"
        case .storage: "Storage"
        case .battery: "Battery"
        case .network: "Network"
        }
    }
}

public struct HealthIssue: Equatable, Sendable, Identifiable {
    public let domain: MetricDomain
    public let level: HealthLevel
    public let shortTag: String
    public let headline: String
    public let detail: String

    public var id: String { "\(domain.rawValue)-\(level.rawValue)" }

    public init(
        domain: MetricDomain,
        level: HealthLevel,
        shortTag: String,
        headline: String,
        detail: String
    ) {
        self.domain = domain
        self.level = level
        self.shortTag = shortTag
        self.headline = headline
        self.detail = detail
    }
}

public struct HealthReport: Equatable, Sendable {
    public let level: HealthLevel
    public let issues: [HealthIssue]
    public let headline: String
    public let summary: String
    public let menuBarTag: String?
    public let domainLevels: [MetricDomain: HealthLevel]

    public init(
        level: HealthLevel,
        issues: [HealthIssue],
        headline: String,
        summary: String,
        menuBarTag: String?,
        domainLevels: [MetricDomain: HealthLevel]
    ) {
        self.level = level
        self.issues = issues
        self.headline = headline
        self.summary = summary
        self.menuBarTag = menuBarTag
        self.domainLevels = domainLevels
    }

    public func level(for domain: MetricDomain) -> HealthLevel {
        domainLevels[domain] ?? .ok
    }

    public static let initial = HealthReport(
        level: .ok,
        issues: [],
        headline: "All systems nominal",
        summary: "Gathering live telemetry…",
        menuBarTag: nil,
        domainLevels: [:]
    )
}

public enum MemoryPressureLevel: Int, Sendable, Equatable {
    case normal = 1
    case warning = 2
    case critical = 4

    public var label: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Elevated"
        case .critical: "Critical"
        }
    }
}

public enum ThermalLevel: Int, Sendable, Equatable, Comparable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    public static func < (lhs: ThermalLevel, rhs: ThermalLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .nominal: "Cool"
        case .fair: "Warm"
        case .serious: "Hot"
        case .critical: "Throttling"
        }
    }
}

public struct LoadAverage: Equatable, Sendable {
    public let one: Double
    public let five: Double
    public let fifteen: Double

    public init(one: Double = 0, five: Double = 0, fifteen: Double = 0) {
        self.one = one
        self.five = five
        self.fifteen = fifteen
    }
}

public struct CPUSample: Equatable, Sendable {
    public let total: Double
    public let user: Double
    public let system: Double
    public let idle: Double
    public let perCore: [Double]
    public let performanceCoreCount: Int
    public let efficiencyCoreCount: Int
    public let loadAverage: LoadAverage

    public init(
        total: Double = 0,
        user: Double = 0,
        system: Double = 0,
        idle: Double = 1,
        perCore: [Double] = [],
        performanceCoreCount: Int = 0,
        efficiencyCoreCount: Int = 0,
        loadAverage: LoadAverage = LoadAverage()
    ) {
        self.total = total
        self.user = user
        self.system = system
        self.idle = idle
        self.perCore = perCore
        self.performanceCoreCount = performanceCoreCount
        self.efficiencyCoreCount = efficiencyCoreCount
        self.loadAverage = loadAverage
    }

    public var logicalCoreCount: Int {
        max(perCore.count, performanceCoreCount + efficiencyCoreCount)
    }
}

public struct MemorySample: Equatable, Sendable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let cachedBytes: UInt64
    public let freeBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let pressure: MemoryPressureLevel

    public init(
        totalBytes: UInt64 = 0,
        usedBytes: UInt64 = 0,
        appBytes: UInt64 = 0,
        wiredBytes: UInt64 = 0,
        compressedBytes: UInt64 = 0,
        cachedBytes: UInt64 = 0,
        freeBytes: UInt64 = 0,
        swapUsedBytes: UInt64 = 0,
        swapTotalBytes: UInt64 = 0,
        pressure: MemoryPressureLevel = .normal
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedBytes = cachedBytes
        self.freeBytes = freeBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.pressure = pressure
    }

    public var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }
}

public struct GPUSample: Equatable, Sendable {
    public let name: String
    public let utilization: Double
    public let rendererUtilization: Double
    public let tilerUtilization: Double
    public let inUseMemoryBytes: UInt64
    public let allocatedMemoryBytes: UInt64

    public init(
        name: String = "Apple GPU",
        utilization: Double = 0,
        rendererUtilization: Double = 0,
        tilerUtilization: Double = 0,
        inUseMemoryBytes: UInt64 = 0,
        allocatedMemoryBytes: UInt64 = 0
    ) {
        self.name = name
        self.utilization = utilization
        self.rendererUtilization = rendererUtilization
        self.tilerUtilization = tilerUtilization
        self.inUseMemoryBytes = inUseMemoryBytes
        self.allocatedMemoryBytes = allocatedMemoryBytes
    }
}

public struct ThermalSample: Equatable, Sendable {
    public let state: ThermalLevel
    public let cpuTemperatureC: Double?
    public let gpuTemperatureC: Double?
    public let fanRPMs: [Int]
    public let systemPowerWatts: Double?

    public init(
        state: ThermalLevel = .nominal,
        cpuTemperatureC: Double? = nil,
        gpuTemperatureC: Double? = nil,
        fanRPMs: [Int] = [],
        systemPowerWatts: Double? = nil
    ) {
        self.state = state
        self.cpuTemperatureC = cpuTemperatureC
        self.gpuTemperatureC = gpuTemperatureC
        self.fanRPMs = fanRPMs
        self.systemPowerWatts = systemPowerWatts
    }

    public var maxFanRPM: Int {
        fanRPMs.max() ?? 0
    }

    public var peakTemperatureC: Double? {
        switch (cpuTemperatureC, gpuTemperatureC) {
        case let (c?, g?): max(c, g)
        case let (c?, nil): c
        case let (nil, g?): g
        case (nil, nil): nil
        }
    }
}

public struct StorageSample: Equatable, Sendable {
    public let totalBytes: UInt64
    public let availableBytes: UInt64
    public let usedBytes: UInt64
    public let readBytesPerSec: Double
    public let writeBytesPerSec: Double

    public init(
        totalBytes: UInt64 = 0,
        availableBytes: UInt64 = 0,
        usedBytes: UInt64 = 0,
        readBytesPerSec: Double = 0,
        writeBytesPerSec: Double = 0
    ) {
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.usedBytes = usedBytes
        self.readBytesPerSec = readBytesPerSec
        self.writeBytesPerSec = writeBytesPerSec
    }

    public var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }

    public var freeRatio: Double {
        guard totalBytes > 0 else { return 1 }
        return min(1, max(0, Double(availableBytes) / Double(totalBytes)))
    }
}

public enum NetworkInterfaceKind: String, Sendable, Equatable {
    case wifi
    case wired
    case cellular
    case other
    case offline

    public var label: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .wired: "Ethernet"
        case .cellular: "Cellular"
        case .other: "Network"
        case .offline: "Offline"
        }
    }

    public var symbolName: String {
        switch self {
        case .wifi: "wifi"
        case .wired: "cable.connector.horizontal"
        case .cellular: "antenna.radiowaves.left.and.right"
        case .other: "network"
        case .offline: "wifi.slash"
        }
    }
}

public struct NetworkSample: Equatable, Sendable {
    public let isConnected: Bool
    public let interfaceKind: NetworkInterfaceKind
    public let interfaceName: String
    public let localIP: String?
    public let downloadBytesPerSec: Double
    public let uploadBytesPerSec: Double

    public init(
        isConnected: Bool = true,
        interfaceKind: NetworkInterfaceKind = .other,
        interfaceName: String = "",
        localIP: String? = nil,
        downloadBytesPerSec: Double = 0,
        uploadBytesPerSec: Double = 0
    ) {
        self.isConnected = isConnected
        self.interfaceKind = interfaceKind
        self.interfaceName = interfaceName
        self.localIP = localIP
        self.downloadBytesPerSec = downloadBytesPerSec
        self.uploadBytesPerSec = uploadBytesPerSec
    }
}

public struct BatterySample: Equatable, Sendable {
    public let percent: Int
    public let isPluggedIn: Bool
    public let isCharging: Bool
    public let isCharged: Bool
    public let timeRemainingMinutes: Int?
    public let healthPercent: Int?
    public let cycleCount: Int?
    public let temperatureC: Double?
    public let systemPowerWatts: Double?
    public let inputPowerWatts: Double?
    public let chargingPowerWatts: Double?

    public init(
        percent: Int,
        isPluggedIn: Bool,
        isCharging: Bool,
        isCharged: Bool,
        timeRemainingMinutes: Int? = nil,
        healthPercent: Int? = nil,
        cycleCount: Int? = nil,
        temperatureC: Double? = nil,
        systemPowerWatts: Double? = nil,
        chargingPowerWatts: Double? = nil,
        inputPowerWatts: Double? = nil
    ) {
        self.percent = percent
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
        self.isCharged = isCharged
        self.timeRemainingMinutes = timeRemainingMinutes
        self.healthPercent = healthPercent
        self.cycleCount = cycleCount
        self.temperatureC = temperatureC
        self.systemPowerWatts = systemPowerWatts
        self.chargingPowerWatts = chargingPowerWatts
        self.inputPowerWatts = inputPowerWatts
    }
}

public struct ProcessUsage: Equatable, Sendable, Identifiable {
    public let pid: Int32
    public let name: String
    public let cpuPercent: Double
    public let memoryBytes: UInt64

    public var id: Int32 { pid }

    public init(pid: Int32, name: String, cpuPercent: Double, memoryBytes: UInt64) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
    }
}

public struct SelfFootprint: Equatable, Sendable {
    public let cpuPercent: Double
    public let memoryBytes: UInt64

    public init(cpuPercent: Double = 0, memoryBytes: UInt64 = 0) {
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
    }
}

public struct TelemetrySnapshot: Equatable, Sendable {
    public let timestamp: Date
    public let uptimeSeconds: TimeInterval
    public let machineName: String
    public let cpu: CPUSample
    public let memory: MemorySample
    public let gpu: GPUSample
    public let thermal: ThermalSample
    public let storage: StorageSample
    public let network: NetworkSample
    public let battery: BatterySample?
    public let topCPUProcesses: [ProcessUsage]
    public let topMemoryProcesses: [ProcessUsage]
    public let selfFootprint: SelfFootprint

    public init(
        timestamp: Date = .now,
        uptimeSeconds: TimeInterval = 0,
        machineName: String = "Mac",
        cpu: CPUSample = CPUSample(),
        memory: MemorySample = MemorySample(),
        gpu: GPUSample = GPUSample(),
        thermal: ThermalSample = ThermalSample(),
        storage: StorageSample = StorageSample(),
        network: NetworkSample = NetworkSample(),
        battery: BatterySample? = nil,
        topCPUProcesses: [ProcessUsage] = [],
        topMemoryProcesses: [ProcessUsage] = [],
        selfFootprint: SelfFootprint = SelfFootprint()
    ) {
        self.timestamp = timestamp
        self.uptimeSeconds = uptimeSeconds
        self.machineName = machineName
        self.cpu = cpu
        self.memory = memory
        self.gpu = gpu
        self.thermal = thermal
        self.storage = storage
        self.network = network
        self.battery = battery
        self.topCPUProcesses = topCPUProcesses
        self.topMemoryProcesses = topMemoryProcesses
        self.selfFootprint = selfFootprint
    }
}

/// Fixed-capacity circular buffer with zero reallocations after reaching capacity.
public struct RingBuffer<Element: Sendable>: Sendable {
    private var storage: [Element] = []
    private var writeIndex: Int = 0
    public let capacity: Int

    public init(capacity: Int) {
        precondition(capacity > 0, "RingBuffer capacity must be > 0")
        self.capacity = capacity
        self.storage.reserveCapacity(capacity)
    }

    public mutating func append(_ element: Element) {
        if storage.count < capacity {
            storage.append(element)
        } else {
            storage[writeIndex] = element
        }
        writeIndex = (writeIndex + 1) % capacity
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }

    public var values: [Element] {
        guard storage.count == capacity else { return storage }
        var result: [Element] = []
        result.reserveCapacity(capacity)
        result.append(contentsOf: storage[writeIndex...])
        result.append(contentsOf: storage[..<writeIndex])
        return result
    }
}
