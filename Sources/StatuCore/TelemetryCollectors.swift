import Darwin
import Foundation
import IOKit
import IOKit.ps

// MARK: - Static System Info

enum SystemIdentity {
    static let totalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    static let pageSizeBytes: UInt64 = {
        var ps: vm_size_t = 0
        if host_page_size(mach_host_self(), &ps) == KERN_SUCCESS, ps > 0 {
            return UInt64(ps)
        }
        return UInt64(max(4096, getpagesize()))
    }()

    static let performanceCoreCount: Int = sysctlInt("hw.perflevel0.logicalcpu") ?? 0
    static let efficiencyCoreCount: Int = sysctlInt("hw.perflevel1.logicalcpu") ?? 0

    static let machineName: String = {
        if let chip = sysctlString("machdep.cpu.brand_string"), !chip.isEmpty {
            return chip
        }
        return sysctlString("hw.model") ?? "Mac"
    }()

    static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - CPU Collector (Mach host_processor_info)

final class CPUCollector {
    private struct CoreTicks {
        let user: UInt32
        let system: UInt32
        let idle: UInt32
        let nice: UInt32
    }

    private var previousTicks: [CoreTicks] = []

    func sample() -> CPUSample {
        var cpuCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &cpuInfo,
            &numCPUInfo
        )
        guard kr == KERN_SUCCESS, let info = cpuInfo else {
            return CPUSample(
                performanceCoreCount: SystemIdentity.performanceCoreCount,
                efficiencyCoreCount: SystemIdentity.efficiencyCoreCount,
                loadAverage: readLoadAverage()
            )
        }
        defer {
            let byteSize = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), byteSize)
        }

        let count = Int(cpuCount)
        let stride = Int(CPU_STATE_MAX)
        var current: [CoreTicks] = []
        current.reserveCapacity(count)

        for i in 0..<count {
            let base = i * stride
            current.append(CoreTicks(
                user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            ))
        }

        defer { previousTicks = current }

        guard previousTicks.count == current.count else {
            return CPUSample(
                perCore: [Double](repeating: 0, count: count),
                performanceCoreCount: SystemIdentity.performanceCoreCount,
                efficiencyCoreCount: SystemIdentity.efficiencyCoreCount,
                loadAverage: readLoadAverage()
            )
        }

        var sumUser: Double = 0
        var sumSystem: Double = 0
        var sumIdle: Double = 0
        var sumTotal: Double = 0
        var perCore: [Double] = []
        perCore.reserveCapacity(count)

        for i in 0..<count {
            let du = Double(current[i].user &- previousTicks[i].user)
                + Double(current[i].nice &- previousTicks[i].nice)
            let ds = Double(current[i].system &- previousTicks[i].system)
            let di = Double(current[i].idle &- previousTicks[i].idle)
            let dt = du + ds + di

            sumUser += du
            sumSystem += ds
            sumIdle += di
            sumTotal += dt

            perCore.append(dt > 0 ? min(1, max(0, (du + ds) / dt)) : 0)
        }

        let userRatio = sumTotal > 0 ? sumUser / sumTotal : 0
        let systemRatio = sumTotal > 0 ? sumSystem / sumTotal : 0
        let idleRatio = sumTotal > 0 ? sumIdle / sumTotal : 1
        let totalUsage = min(1, max(0, userRatio + systemRatio))

        return CPUSample(
            total: totalUsage,
            user: userRatio,
            system: systemRatio,
            idle: idleRatio,
            perCore: perCore,
            performanceCoreCount: SystemIdentity.performanceCoreCount,
            efficiencyCoreCount: SystemIdentity.efficiencyCoreCount,
            loadAverage: readLoadAverage()
        )
    }

    private func readLoadAverage() -> LoadAverage {
        var avg = [Double](repeating: 0, count: 3)
        guard getloadavg(&avg, 3) == 3 else { return LoadAverage() }
        return LoadAverage(one: avg[0], five: avg[1], fifteen: avg[2])
    }
}

// MARK: - Memory Collector (Mach host_statistics64 + sysctl pressure/swap)

enum MemoryCollector {
    static func sample() -> MemorySample {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )

        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }

        let total = SystemIdentity.totalMemoryBytes
        guard kr == KERN_SUCCESS else {
            return MemorySample(totalBytes: total)
        }

        let pageSize = SystemIdentity.pageSizeBytes
        let internalPages = UInt64(vmStats.internal_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let appBytes = internalPages > purgeablePages
            ? (internalPages - purgeablePages) * pageSize
            : 0
        let wiredBytes = UInt64(vmStats.wire_count) * pageSize
        let compressedBytes = UInt64(vmStats.compressor_page_count) * pageSize
        let cachedBytes = (UInt64(vmStats.external_page_count) + purgeablePages) * pageSize
        let usedBytes = min(total, appBytes + wiredBytes + compressedBytes)
        let freeBytes = total > usedBytes ? total - usedBytes : 0

        let pressureRaw = SystemIdentity.sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
        let pressure = MemoryPressureLevel(rawValue: pressureRaw) ?? .normal

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapOK = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0

        return MemorySample(
            totalBytes: total,
            usedBytes: usedBytes,
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            cachedBytes: cachedBytes,
            freeBytes: freeBytes,
            swapUsedBytes: swapOK ? swap.xsu_used : 0,
            swapTotalBytes: swapOK ? swap.xsu_total : 0,
            pressure: pressure
        )
    }
}

// MARK: - GPU Collector (IOKit IOAccelerator)

final class GPUCollector {
    private struct CachedAccelerator {
        let service: io_service_t
        let name: String
    }

    private let perfStatsKey: CFString = "PerformanceStatistics" as CFString
    private let modelKey: CFString = "model" as CFString

    private var accelerators: [CachedAccelerator] = []

    init() {
        discoverAccelerators()
    }

    deinit {
        releaseAccelerators()
    }

    func sample() -> GPUSample {
        if accelerators.isEmpty {
            discoverAccelerators()
        }

        if let sample = readFromCachedAccelerators() {
            return sample
        }

        // Re-discover once in case GPU topology changed (e.g. eGPU detach/attach).
        discoverAccelerators()
        return readFromCachedAccelerators() ?? GPUSample()
    }

    private func discoverAccelerators() {
        releaseAccelerators()

        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOAccelerator"),
            &iterator
        )
        guard kr == kIOReturnSuccess else { return }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            let modelName = (IORegistryEntryCreateCFProperty(
                service,
                modelKey,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String) ?? "Apple GPU"
            accelerators.append(CachedAccelerator(service: service, name: modelName))
        }
    }

    private func releaseAccelerators() {
        for accel in accelerators {
            IOObjectRelease(accel.service)
        }
        accelerators.removeAll(keepingCapacity: true)
    }

    private func readFromCachedAccelerators() -> GPUSample? {
        var best = GPUSample()
        var found = false

        for accel in accelerators {
            guard let stats = IORegistryEntryCreateCFProperty(
                accel.service,
                perfStatsKey,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] else {
                continue
            }

            let deviceUtil = (stats["Device Utilization %"] as? NSNumber)?.doubleValue
                ?? (stats["GPU Activity(%)"] as? NSNumber)?.doubleValue
                ?? 0
            let rendererUtil = (stats["Renderer Utilization %"] as? NSNumber)?.doubleValue ?? deviceUtil
            let tilerUtil = (stats["Tiler Utilization %"] as? NSNumber)?.doubleValue ?? deviceUtil
            let inUse = (stats["In use system memory"] as? NSNumber)?.uint64Value ?? 0
            let alloc = (stats["Alloc system memory"] as? NSNumber)?.uint64Value ?? 0

            let candidate = GPUSample(
                name: accel.name,
                utilization: min(1, max(0, deviceUtil / 100.0)),
                rendererUtilization: min(1, max(0, rendererUtil / 100.0)),
                tilerUtilization: min(1, max(0, tilerUtil / 100.0)),
                inUseMemoryBytes: inUse,
                allocatedMemoryBytes: alloc
            )
            if !found || candidate.utilization >= best.utilization {
                best = candidate
                found = true
            }
        }

        return found ? best : nil
    }
}

// MARK: - Storage Collector (APFS Capacity + IOBlockStorageDriver Throughput)

final class StorageCollector {
    private var prevReadBytes: UInt64?
    private var prevWriteBytes: UInt64?
    private var prevTimestamp: ContinuousClock.Instant?
    private var cachedCapacity: (total: UInt64, available: UInt64, used: UInt64) = (0, 0, 0)
    private var lastCapacityCheck: ContinuousClock.Instant?

    func sample(forceCapacityRefresh: Bool = false) -> StorageSample {
        let now = ContinuousClock.now
        if forceCapacityRefresh || lastCapacityCheck == nil || now - (lastCapacityCheck ?? now) >= .seconds(30) {
            cachedCapacity = readCapacity()
            lastCapacityCheck = now
        }

        let (readBytes, writeBytes) = readIOBytes()
        var readRate = 0.0
        var writeRate = 0.0

        if let pr = prevReadBytes, let pw = prevWriteBytes, let pt = prevTimestamp {
            let dt = secondsBetween(pt, now)
            if dt > 0.1 {
                if readBytes >= pr {
                    readRate = Double(readBytes - pr) / dt
                }
                if writeBytes >= pw {
                    writeRate = Double(writeBytes - pw) / dt
                }
            }
        }
        prevReadBytes = readBytes
        prevWriteBytes = writeBytes
        prevTimestamp = now

        return StorageSample(
            totalBytes: cachedCapacity.total,
            availableBytes: cachedCapacity.available,
            usedBytes: cachedCapacity.used,
            readBytesPerSec: readRate,
            writeBytesPerSec: writeRate
        )
    }

    private func readCapacity() -> (total: UInt64, available: UInt64, used: UInt64) {
        let rootURL = URL(fileURLWithPath: "/")
        if let vals = try? rootURL.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ]),
           let total = vals.volumeTotalCapacity,
           let avail = vals.volumeAvailableCapacityForImportantUsage,
           total > 0
        {
            let totalU = UInt64(total)
            let availU = UInt64(max(0, avail))
            let usedU = totalU > availU ? totalU - availU : 0
            return (totalU, availU, usedU)
        }

        var st = statfs()
        guard statfs("/", &st) == 0 else { return (0, 0, 0) }
        let blockSize = UInt64(st.f_bsize)
        let totalU = UInt64(st.f_blocks) * blockSize
        let availU = UInt64(st.f_bavail) * blockSize
        let usedU = totalU > availU ? totalU - availU : 0
        return (totalU, availU, usedU)
    }

    private func readIOBytes() -> (UInt64, UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOBlockStorageDriver"),
            &iterator
        ) == kIOReturnSuccess else {
            return (0, 0)
        }
        defer { IOObjectRelease(iterator) }

        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0

        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            if let statsRef = IORegistryEntryCreateCFProperty(
                service,
                "Statistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] {
                totalRead &+= (statsRef["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                totalWrite &+= (statsRef["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            }
        }
        return (totalRead, totalWrite)
    }
}

// MARK: - Network Collector (getifaddrs)

final class NetworkCollector {
    private var prevInBytes: UInt64?
    private var prevOutBytes: UInt64?
    private var prevTimestamp: ContinuousClock.Instant?

    func sample(isConnected: Bool, interfaceKind: NetworkInterfaceKind, primaryInterface: String?) -> NetworkSample {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else {
            return NetworkSample(isConnected: isConnected, interfaceKind: interfaceKind)
        }
        defer { freeifaddrs(first) }

        var inBytes: UInt64 = 0
        var outBytes: UInt64 = 0
        var primaryIP: String?
        var fallbackIP: String?
        var fallbackIface = ""

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let ifa = current.pointee
            cursor = ifa.ifa_next

            let flags = Int32(ifa.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let cName = ifa.ifa_name,
                  Self.isPhysicalInterfaceName(cName),
                  let addr = ifa.ifa_addr
            else { continue }

            let family = Int32(addr.pointee.sa_family)
            if family == AF_LINK, let data = ifa.ifa_data {
                let netData = data.assumingMemoryBound(to: if_data.self).pointee
                inBytes &+= UInt64(netData.ifi_ibytes)
                outBytes &+= UInt64(netData.ifi_obytes)
            } else if family == AF_INET {
                let ip: String? = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sinPtr in
                    var sinAddr = sinPtr.pointee.sin_addr
                    return withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(INET_ADDRSTRLEN)) { buf in
                        guard let base = buf.baseAddress,
                              inet_ntop(AF_INET, &sinAddr, base, socklen_t(INET_ADDRSTRLEN)) != nil
                        else { return nil }
                        return String(cString: base)
                    }
                }
                if let ip {
                    let name = String(cString: cName)
                    if name == primaryInterface {
                        primaryIP = ip
                    } else if fallbackIP == nil {
                        fallbackIP = ip
                        fallbackIface = name
                    }
                }
            }
        }

        let now = ContinuousClock.now
        var downRate = 0.0
        var upRate = 0.0
        if let pi = prevInBytes, let po = prevOutBytes, let pt = prevTimestamp {
            let dt = secondsBetween(pt, now)
            if dt > 0.1 {
                if inBytes >= pi { downRate = Double(inBytes - pi) / dt }
                if outBytes >= po { upRate = Double(outBytes - po) / dt }
            }
        }
        prevInBytes = inBytes
        prevOutBytes = outBytes
        prevTimestamp = now

        let activeName = primaryInterface ?? fallbackIface
        return NetworkSample(
            isConnected: isConnected,
            interfaceKind: isConnected ? interfaceKind : .offline,
            interfaceName: activeName,
            localIP: primaryIP ?? fallbackIP,
            downloadBytesPerSec: downRate,
            uploadBytesPerSec: upRate
        )
    }

    // Sum physical NICs only (en*, pdp_ip*) to avoid double-counting utun/bridge/awdl virtual traffic.
    private static func isPhysicalInterfaceName(_ cName: UnsafePointer<CChar>) -> Bool {
        if cName[0] == 101 && cName[1] == 110 { return true } // "en*"
        return strncmp(cName, "pdp_ip", 6) == 0
    }
}

// MARK: - Battery Collector (IOKit AppleSmartBattery)

enum BatteryCollector {
    static func sample() -> BatterySample? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSmartBattery")
        )
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = propsRef?.takeRetainedValue() as? [String: Any]
        else { return nil }

        return parse(dict)
    }

    static func parse(_ dict: [String: Any]) -> BatterySample {
        let currentCap = (dict["CurrentCapacity"] as? NSNumber)?.intValue ?? 0
        let maxCap = max(1, (dict["MaxCapacity"] as? NSNumber)?.intValue ?? 100)
        let percent = min(100, max(0, (currentCap * 100) / maxCap))

        let isPluggedIn = (dict["ExternalConnected"] as? Bool)
            ?? (dict["AppleRawExternalConnected"] as? Bool)
            ?? false
        let isCharging = (dict["IsCharging"] as? Bool) ?? false
        let isCharged = (dict["FullyCharged"] as? Bool) ?? (isPluggedIn && !isCharging && percent >= 99)

        let rawTime: Int? = {
            let key = isCharging ? "AvgTimeToFull" : "AvgTimeToEmpty"
            let t = (dict[key] as? NSNumber)?.intValue ?? (dict["TimeRemaining"] as? NSNumber)?.intValue
            guard let t, t > 0, t < 65_535 else { return nil }
            return t
        }()

        let cycleCount = (dict["CycleCount"] as? NSNumber)?.intValue
        let batteryData = dict["BatteryData"] as? [String: Any]
        let designCap = (dict["DesignCapacity"] as? NSNumber)?.doubleValue
            ?? (batteryData?["DesignCapacity"] as? NSNumber)?.doubleValue
        let rawMaxCap = (dict["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
            ?? (batteryData?["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
            ?? (dict["NominalChargeCapacity"] as? NSNumber)?.doubleValue
        let healthPercent: Int? = {
            guard let d = designCap, let r = rawMaxCap, d > 0 else { return nil }
            return min(100, max(1, Int(((r / d) * 100.0).rounded())))
        }()

        let tempC: Double? = {
            guard let raw = (dict["Temperature"] as? NSNumber)?.doubleValue else { return nil }
            let c = raw / 100.0
            return (c > 0 && c < 85) ? c : nil
        }()

        let telemetry = dict["PowerTelemetryData"] as? [String: Any]
        func watts(_ key: String) -> Double? {
            guard let mw = (telemetry?[key] as? NSNumber)?.doubleValue,
                  (0...1_000_000).contains(mw) else { return nil }
            return mw / 1000
        }

        // Input includes the Mac's load. Only positive battery current charges the cells.
        let chargingWatts: Double? = {
            guard isPluggedIn else { return nil }
            guard isCharging else { return 0 }
            if let power = watts("BatteryPower"), power > 0 { return power }
            guard let mv = (dict["Voltage"] as? NSNumber)?.doubleValue,
                  (1...50_000).contains(mv),
                  let ma = (dict["InstantAmperage"] as? NSNumber ?? dict["Amperage"] as? NSNumber)?.doubleValue,
                  (0...50_000).contains(ma) else { return nil }
            return mv * ma / 1_000_000
        }()

        return BatterySample(
            percent: percent,
            isPluggedIn: isPluggedIn,
            isCharging: isCharging,
            isCharged: isCharged,
            timeRemainingMinutes: rawTime,
            healthPercent: healthPercent,
            cycleCount: cycleCount,
            temperatureC: tempC,
            systemPowerWatts: watts("SystemLoad"),
            chargingPowerWatts: chargingWatts,
            inputPowerWatts: isPluggedIn ? watts("SystemPowerIn") : nil
        )
    }
}

// MARK: - On-Demand Process Collector (libproc syscalls — never spawns `ps`/`top`)

final class ProcessCollector {
    private struct Candidate {
        let pid: Int32
        let cpuPercent: Double
        let memoryBytes: UInt64
    }

    private var previousCPUTimeNS: [Int32: UInt64] = [:]
    private var nextCPUTimeNS: [Int32: UInt64] = [:]
    private var previousSampleTime: ContinuousClock.Instant?
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64
    private var nameCache: [Int32: String] = [:]
    private var pidBuffer: [pid_t] = []
    private var pathBuffer = [UInt8](repeating: 0, count: 1024)

    init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        self.timebaseNumer = UInt64(max(1, info.numer))
        self.timebaseDenom = UInt64(max(1, info.denom))
    }

    func reset() {
        previousCPUTimeNS.removeAll(keepingCapacity: true)
        previousSampleTime = nil
    }

    func sample(limit: Int = 5) -> (topCPU: [ProcessUsage], topMemory: [ProcessUsage]) {
        let bufferBytes = proc_listallpids(nil, 0)
        guard bufferBytes > 0 else { return ([], []) }

        let pidCount = Int(bufferBytes) / MemoryLayout<pid_t>.stride + 32
        if pidBuffer.count < pidCount {
            pidBuffer = [pid_t](repeating: 0, count: pidCount)
        }
        let filledBytes = proc_listallpids(&pidBuffer, Int32(pidBuffer.count * MemoryLayout<pid_t>.stride))
        guard filledBytes > 0 else { return ([], []) }

        let actualCount = Int(filledBytes) / MemoryLayout<pid_t>.stride
        let now = ContinuousClock.now
        let elapsedNS: Double? = previousSampleTime.map { secondsBetween($0, now) * 1_000_000_000.0 }

        nextCPUTimeNS.removeAll(keepingCapacity: true)
        if nextCPUTimeNS.capacity < actualCount {
            nextCPUTimeNS.reserveCapacity(actualCount)
        }

        let k = max(0, limit)
        var topCPUCandidates: [Candidate] = []
        var topMemCandidates: [Candidate] = []
        topCPUCandidates.reserveCapacity(k)
        topMemCandidates.reserveCapacity(k)

        var taskInfo = proc_taskinfo()
        let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let myPid = getpid()
        let timebaseScale = Double(timebaseNumer) / Double(timebaseDenom)

        for i in 0..<actualCount {
            let pid = pidBuffer[i]
            guard pid > 0 else { continue }

            let ret = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, taskInfoSize)
            guard ret == taskInfoSize else { continue }

            let totalMachTime = taskInfo.pti_total_user &+ taskInfo.pti_total_system
            // Avoid overflow: convert via Double for large lifetimes.
            let totalNS = UInt64(Double(totalMachTime) * timebaseScale)
            nextCPUTimeNS[pid] = totalNS

            guard k > 0 else { continue }

            var cpuPct = 0.0
            if let dtNS = elapsedNS, dtNS > 100_000_000, let prevNS = previousCPUTimeNS[pid], totalNS >= prevNS {
                cpuPct = (Double(totalNS - prevNS) / dtNS) * 100.0
            }

            let rss = taskInfo.pti_resident_size
            // Maintain bounded top-K lists in-place and defer name resolution to only the winning PIDs.
            if cpuPct >= 0.5 {
                if topCPUCandidates.count < k || cpuPct > topCPUCandidates[k - 1].cpuPercent {
                    insertTopK(
                        Candidate(pid: pid, cpuPercent: cpuPct, memoryBytes: rss),
                        into: &topCPUCandidates,
                        limit: k,
                        isHigher: { $0.cpuPercent > $1.cpuPercent }
                    )
                }
            }

            if cpuPct >= 0.5 || rss >= 32 * 1024 * 1024 || pid == myPid {
                if topMemCandidates.count < k || rss > topMemCandidates[k - 1].memoryBytes {
                    insertTopK(
                        Candidate(pid: pid, cpuPercent: cpuPct, memoryBytes: rss),
                        into: &topMemCandidates,
                        limit: k,
                        isHigher: { $0.memoryBytes > $1.memoryBytes }
                    )
                }
            }
        }

        // Prune exited PIDs from the name cache so memory stays bounded.
        if nameCache.count > nextCPUTimeNS.count + 64 {
            nameCache = nameCache.filter { nextCPUTimeNS[$0.key] != nil }
        }

        swap(&previousCPUTimeNS, &nextCPUTimeNS)
        previousSampleTime = now

        let topCPU = topCPUCandidates.map {
            ProcessUsage(
                pid: $0.pid,
                name: cachedProcessName(for: $0.pid),
                cpuPercent: $0.cpuPercent,
                memoryBytes: $0.memoryBytes
            )
        }
        let topMem = topMemCandidates.map {
            ProcessUsage(
                pid: $0.pid,
                name: cachedProcessName(for: $0.pid),
                cpuPercent: $0.cpuPercent,
                memoryBytes: $0.memoryBytes
            )
        }

        return (topCPU, topMem)
    }

    private func insertTopK(
        _ candidate: Candidate,
        into list: inout [Candidate],
        limit: Int,
        isHigher: (Candidate, Candidate) -> Bool
    ) {
        var idx = list.count
        while idx > 0 && isHigher(candidate, list[idx - 1]) {
            idx -= 1
        }
        if idx < limit {
            list.insert(candidate, at: idx)
            if list.count > limit {
                list.removeLast()
            }
        }
    }

    private func cachedProcessName(for pid: Int32) -> String {
        if let cached = nameCache[pid] { return cached }

        let len = pathBuffer.withUnsafeMutableBytes { raw in
            proc_pidpath(pid, raw.baseAddress, UInt32(raw.count))
        }
        let name: String
        if len > 0 {
            let slice = pathBuffer[0..<Int(len)]
            let start = slice.lastIndex(of: UInt8(ascii: "/")).map { slice.index(after: $0) } ?? slice.startIndex
            if start < slice.endIndex {
                name = String(decoding: slice[start...], as: UTF8.self)
            } else {
                name = String(decoding: slice, as: UTF8.self)
            }
        } else {
            name = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { buf in
                let nLen = proc_name(pid, buf.baseAddress, UInt32(buf.count))
                if nLen > 0 {
                    return String(decoding: buf.prefix(Int(nLen)), as: UTF8.self)
                }
                return "pid \(pid)"
            }
        }
        nameCache[pid] = name
        return name
    }
}

// MARK: - Self Footprint Collector (Statu's own live CPU% & phys_footprint)

final class SelfFootprintCollector {
    private var prevCPUTimeSec: Double?
    private var prevWallTime: ContinuousClock.Instant?

    func sample() -> SelfFootprint {
        // Physical memory footprint (matches Activity Monitor's "Memory" column)
        var vmInfo = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let vmOK = withUnsafeMutablePointer(to: &vmInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &vmCount) == KERN_SUCCESS
            }
        }
        let memoryBytes = vmOK ? UInt64(vmInfo.phys_footprint) : 0

        // Self CPU time (live + terminated threads)
        var basicInfo = mach_task_basic_info()
        var basicCount = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
        )
        let basicOK = withUnsafeMutablePointer(to: &basicInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &basicCount) == KERN_SUCCESS
            }
        }

        var threadTimes = task_thread_times_info()
        var ttCount = mach_msg_type_number_t(
            MemoryLayout<task_thread_times_info>.size / MemoryLayout<natural_t>.size
        )
        let ttOK = withUnsafeMutablePointer(to: &threadTimes) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(ttCount)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_THREAD_TIMES_INFO), intPtr, &ttCount) == KERN_SUCCESS
            }
        }

        var totalCPUSec = 0.0
        if basicOK {
            totalCPUSec += timeValueSeconds(basicInfo.user_time) + timeValueSeconds(basicInfo.system_time)
        }
        if ttOK {
            totalCPUSec += timeValueSeconds(threadTimes.user_time) + timeValueSeconds(threadTimes.system_time)
        }

        let now = ContinuousClock.now
        var cpuPct = 0.0
        if let prevCPU = prevCPUTimeSec, let prevWall = prevWallTime {
            let dt = secondsBetween(prevWall, now)
            if dt > 0.1 && totalCPUSec >= prevCPU {
                cpuPct = ((totalCPUSec - prevCPU) / dt) * 100.0
            }
        }
        prevCPUTimeSec = totalCPUSec
        prevWallTime = now

        return SelfFootprint(cpuPercent: cpuPct, memoryBytes: memoryBytes)
    }

    private func timeValueSeconds(_ tv: time_value_t) -> Double {
        Double(tv.seconds) + Double(tv.microseconds) / 1_000_000.0
    }
}

// MARK: - Helpers

func secondsBetween(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Double {
    let d = end - start
    return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
}
