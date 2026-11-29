import Foundation
import IOKit

public struct SMCSample: Sendable, Equatable {
    public let cpuTemperatureC: Double?
    public let gpuTemperatureC: Double?
    public let fanRPMs: [Int]
    public let systemPowerWatts: Double?

    public static let empty = SMCSample(
        cpuTemperatureC: nil,
        gpuTemperatureC: nil,
        fanRPMs: [],
        systemPowerWatts: nil
    )
}

/// Low-overhead AppleSMC reader that probes valid keys once and caches their metadata
/// so steady-state reads make a single IOKit struct call per key.
final class SMCReader {
    // Exact 80-byte C layout expected by AppleSMC's user client (selector 2).
    private struct SMCVersion {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct SMCPowerLimitData {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    private struct SMCKeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        var _pad1: UInt8 = 0
        var _pad2: UInt8 = 0
        var _pad3: UInt8 = 0
    }

    private struct SMCParamStruct {
        var key: UInt32 = 0
        var vers = SMCVersion()
        var pLimitData = SMCPowerLimitData()
        var keyInfo = SMCKeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var _pad: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    private struct CachedKey {
        let code: UInt32
        let dataSize: UInt32
        let dataType: UInt32
    }

    private static let kSMCReadKey: UInt8 = 5
    private static let kSMCGetKeyInfo: UInt8 = 9
    private static let typeFlt = fourCC("flt ")
    private static let typeSp78 = fourCC("sp78")
    private static let typeFpe2 = fourCC("fpe2")
    private static let typeUi8 = fourCC("ui8 ")
    private static let typeUi16 = fourCC("ui16")

    private var connection: io_connect_t = 0
    private var cpuTempKeys: [CachedKey] = []
    private var gpuTempKeys: [CachedKey] = []
    private var fanKeys: [CachedKey] = []
    private var powerKey: CachedKey?

    init() {
        precondition(MemoryLayout<SMCParamStruct>.size == 80, "SMCParamStruct must be 80 bytes")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }

        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else {
            connection = 0
            return
        }

        probeKeys()
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    func read(includeTempsAndFans: Bool) -> SMCSample {
        guard connection != 0 else { return .empty }

        let power = powerKey.flatMap(readNumericValue).flatMap { ($0 > 0.5 && $0 < 400) ? $0 : nil }
        guard includeTempsAndFans else {
            return SMCSample(cpuTemperatureC: nil, gpuTemperatureC: nil, fanRPMs: [], systemPowerWatts: power)
        }

        let cpuTemp = averageTemperature(from: cpuTempKeys)
        let gpuTemp = averageTemperature(from: gpuTempKeys)
        let fans = fanKeys.compactMap { key -> Int? in
            guard let rpm = readNumericValue(key), rpm >= 0, rpm < 20_000 else { return nil }
            return Int(rpm.rounded())
        }

        return SMCSample(
            cpuTemperatureC: cpuTemp,
            gpuTemperatureC: gpuTemp,
            fanRPMs: fans,
            systemPowerWatts: power
        )
    }

    private func probeKeys() {
        // Covers M1 / M2 / M3 / M4+ Apple Silicon & Intel Mac SMC sensor names; keep at most 4 per group for minimal overhead.
        let cpuCandidates = [
            "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b",
            "Te05", "Te0L", "Te0P", "Te0S", "Tc0a", "TC0P", "TC0D"
        ]
        for name in cpuCandidates where cpuTempKeys.count < 4 {
            if let key = lookupKey(name), let v = readNumericValue(key), v > 10 && v < 120 {
                cpuTempKeys.append(key)
            }
        }

        let gpuCandidates = ["Tg05", "Tg0D", "Tg0L", "Tg0T", "Tg0f", "Tg0j", "TG0P", "TG0D"]
        for name in gpuCandidates where gpuTempKeys.count < 3 {
            if let key = lookupKey(name), let v = readNumericValue(key), v > 10 && v < 120 {
                gpuTempKeys.append(key)
            }
        }

        if let fNumKey = lookupKey("FNum"), let fanCount = readNumericValue(fNumKey) {
            let count = min(4, max(0, Int(fanCount)))
            for idx in 0..<count {
                if let key = lookupKey("F\(idx)Ac") {
                    fanKeys.append(key)
                }
            }
        }

        if let key = lookupKey("PSTR"), let w = readNumericValue(key), w > 0.5 && w < 400 {
            powerKey = key
        }
    }

    private func averageTemperature(from keys: [CachedKey]) -> Double? {
        var sum = 0.0
        var count = 0
        for key in keys {
            if let v = readNumericValue(key), v > 10 && v < 125 {
                sum += v
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : nil
    }

    private func lookupKey(_ name: String) -> CachedKey? {
        var input = SMCParamStruct()
        var output = SMCParamStruct()
        input.key = Self.fourCC(name)
        input.data8 = Self.kSMCGetKeyInfo
        var outSize = MemoryLayout<SMCParamStruct>.size

        let kr = IOConnectCallStructMethod(
            connection,
            2,
            &input,
            MemoryLayout<SMCParamStruct>.size,
            &output,
            &outSize
        )
        guard kr == kIOReturnSuccess, output.result == 0, output.keyInfo.dataSize > 0 else {
            return nil
        }
        return CachedKey(
            code: input.key,
            dataSize: output.keyInfo.dataSize,
            dataType: output.keyInfo.dataType
        )
    }

    private func readNumericValue(_ key: CachedKey) -> Double? {
        var input = SMCParamStruct()
        var output = SMCParamStruct()
        input.key = key.code
        input.keyInfo.dataSize = key.dataSize
        input.data8 = Self.kSMCReadKey
        var outSize = MemoryLayout<SMCParamStruct>.size

        let kr = IOConnectCallStructMethod(
            connection,
            2,
            &input,
            MemoryLayout<SMCParamStruct>.size,
            &output,
            &outSize
        )
        guard kr == kIOReturnSuccess, output.result == 0 else { return nil }

        return withUnsafeBytes(of: output.bytes) { raw -> Double? in
            switch key.dataType {
            case Self.typeFlt where key.dataSize == 4:
                return Double(raw.loadUnaligned(as: Float.self))
            case Self.typeSp78 where key.dataSize == 2:
                let hi = Int8(bitPattern: raw[0])
                let lo = raw[1]
                return Double(hi) + Double(lo) / 256.0
            case Self.typeFpe2 where key.dataSize == 2:
                let val = (UInt16(raw[0]) << 8) | UInt16(raw[1])
                return Double(val) / 4.0
            case Self.typeUi8 where key.dataSize == 1:
                return Double(raw[0])
            case Self.typeUi16 where key.dataSize == 2:
                let val = (UInt16(raw[0]) << 8) | UInt16(raw[1])
                return Double(val)
            default:
                return nil
            }
        }
    }

    private static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }
}
