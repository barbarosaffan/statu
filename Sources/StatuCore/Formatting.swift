import Foundation

public enum StatuFormat {
    public static func bytes(_ value: UInt64, decimals: Int = 1) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var scaled = Double(value)
        var idx = 0
        while scaled >= 1024 && idx < units.count - 1 {
            scaled /= 1024
            idx += 1
        }
        if idx == 0 {
            return "\(value) B"
        }
        if scaled >= 100 || decimals == 0 {
            return String(format: "%.0f %@", scaled, units[idx])
        }
        return String(format: "%.\(decimals)f %@", scaled, units[idx])
    }

    public static func compactBytes(_ value: UInt64) -> String {
        let units = ["B", "K", "M", "G", "T"]
        var scaled = Double(value)
        var idx = 0
        while scaled >= 1024 && idx < units.count - 1 {
            scaled /= 1024
            idx += 1
        }
        if idx == 0 { return "\(value)B" }
        if scaled >= 10 { return String(format: "%.0f%@", scaled, units[idx]) }
        return String(format: "%.1f%@", scaled, units[idx])
    }

    public static func rate(_ bytesPerSec: Double) -> String {
        guard bytesPerSec >= 1 else { return "0 B/s" }
        return "\(bytes(UInt64(bytesPerSec), decimals: 1))/s"
    }

    public static func compactRate(_ bytesPerSec: Double) -> String {
        guard bytesPerSec >= 1024 else { return "0K" }
        let units = ["B", "K", "M", "G"]
        var scaled = bytesPerSec
        var idx = 0
        while scaled >= 1024 && idx < units.count - 1 {
            scaled /= 1024
            idx += 1
        }
        if scaled >= 10 {
            return String(format: "%.0f%@", scaled, units[idx])
        }
        return String(format: "%.1f%@", scaled, units[idx])
    }

    public static func percent(_ ratio: Double) -> String {
        let clamped = Int((min(1, max(0, ratio)) * 100).rounded())
        return "\(clamped)%"
    }

    public static func temperature(_ celsius: Double, useFahrenheit: Bool = false) -> String {
        if useFahrenheit {
            let f = celsius * 9.0 / 5.0 + 32.0
            return String(format: "%.0f°F", f)
        }
        return String(format: "%.0f°C", celsius)
    }

    public static func watts(_ watts: Double) -> String {
        if watts >= 100 {
            return String(format: "%.0fW", watts)
        }
        return String(format: "%.1fW", watts)
    }

    public static func uptime(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int(seconds) / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            return "\(days)d \(hours)h"
        }
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(minutes)m"
    }

    public static func durationMinutes(_ minutes: Int) -> String {
        let clamped = max(0, minutes)
        let h = clamped / 60
        let m = clamped % 60
        if h > 0 {
            return "\(h)h \(m)m"
        }
        return "\(m)m"
    }
}
