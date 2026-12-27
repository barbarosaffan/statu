import StatuCore
import SwiftUI

extension HealthLevel {
    var accentColor: Color {
        switch self {
        case .ok: Color(red: 0.19, green: 0.82, blue: 0.35)
        case .attention: Color(red: 1.0, green: 0.62, blue: 0.04)
        case .critical: Color(red: 1.0, green: 0.27, blue: 0.23)
        }
    }

    var symbolName: String {
        switch self {
        case .ok: "checkmark"
        case .attention: "exclamationmark"
        case .critical: "exclamationmark.triangle.fill"
        }
    }
}

struct HealthBadgeRing: View {
    let level: HealthLevel

    var body: some View {
        ZStack {
            Circle()
                .fill(level.accentColor.opacity(0.16))
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [level.accentColor.opacity(0.85), level.accentColor.opacity(0.35)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 2
                )
            Image(systemName: level.symbolName)
                .font(.system(size: level == .critical ? 14 : 15, weight: .bold))
                .foregroundStyle(level.accentColor)
        }
        .frame(width: 36, height: 36)
        .accessibilityLabel("System health: \(level.label)")
    }
}

/// Fast Canvas-drawn area sparkline with zero Swift Charts layout overhead.
struct SparklineView: View {
    let values: [Double]
    let tint: Color

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            guard values.count >= 2, size.width > 1, size.height > 1 else {
                // Draw subtle baseline while initial history gathers.
                var base = Path()
                base.move(to: CGPoint(x: 0, y: size.height - 1))
                base.addLine(to: CGPoint(x: size.width, y: size.height - 1))
                context.stroke(base, with: .color(tint.opacity(0.25)), lineWidth: 1)
                return
            }

            let stepX = size.width / CGFloat(values.count - 1)
            let topPad: CGFloat = 2
            let usableHeight = max(1, size.height - topPad - 1)

            var linePath = Path()
            for (idx, raw) in values.enumerated() {
                let clamped = min(1, max(0, raw))
                let pt = CGPoint(
                    x: CGFloat(idx) * stepX,
                    y: topPad + usableHeight * (1 - CGFloat(clamped))
                )
                if idx == 0 {
                    linePath.move(to: pt)
                } else {
                    linePath.addLine(to: pt)
                }
            }

            var fillPath = linePath
            fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
            fillPath.addLine(to: CGPoint(x: 0, y: size.height))
            fillPath.closeSubpath()

            context.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [tint.opacity(0.28), tint.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(
                linePath,
                with: .color(tint.opacity(0.92)),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )
        }
        .accessibilityHidden(true)
    }
}

struct MetricCard<Visual: View>: View {
    let title: String
    let value: String
    let badge: String?
    let subtitle: String
    let level: HealthLevel
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let visual: () -> Visual

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(level.accentColor)
                        .frame(width: 6.5, height: 6.5)
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    if let badge {
                        Text(badge)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(level == .ok ? .secondary : level.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(level == .ok ? Color.primary.opacity(0.06) : level.accentColor.opacity(0.14))
                            )
                    }
                }

                Text(value)
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                visual()
                    .frame(height: 22)

                Text(subtitle)
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color.primary.opacity(0.09) : Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? level.accentColor.opacity(0.55)
                            : (level == .ok ? Color.primary.opacity(0.07) : level.accentColor.opacity(0.35)),
                        lineWidth: isSelected ? 1.25 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
    }
}

struct MemoryBreakdownBar: View {
    let memory: MemorySample

    var body: some View {
        GeometryReader { geo in
            let total = max(1, Double(memory.totalBytes))
            let appW = geo.size.width * CGFloat(Double(memory.appBytes) / total)
            let wiredW = geo.size.width * CGFloat(Double(memory.wiredBytes) / total)
            let compW = geo.size.width * CGFloat(Double(memory.compressedBytes) / total)

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                HStack(spacing: 1) {
                    Rectangle().fill(Color.accentColor.opacity(0.85)).frame(width: max(0, appW))
                    Rectangle().fill(Color.purple.opacity(0.75)).frame(width: max(0, wiredW))
                    Rectangle().fill(Color.orange.opacity(0.85)).frame(width: max(0, compW))
                }
                .clipShape(Capsule(style: .continuous))
            }
        }
        .frame(height: 7)
    }
}

struct StorageUsageBar: View {
    let ratio: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                Capsule(style: .continuous)
                    .fill(tint.opacity(0.85))
                    .frame(width: max(4, geo.size.width * CGFloat(min(1, max(0, ratio)))))
            }
        }
        .frame(height: 7)
    }
}

struct CoreBarsView: View {
    let perCore: [Double]
    let pCount: Int
    let eCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(perCore.enumerated()), id: \.offset) { idx, usage in
                    // Apple Silicon lists E-cores first in host_processor_info on M-series Macs.
                    let isEfficiency = eCount > 0 && idx < eCount
                    let barColor: Color = usage >= 0.85
                        ? HealthLevel.critical.accentColor
                        : (isEfficiency ? Color.teal : Color.accentColor)

                    VStack(spacing: 2) {
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                                .frame(height: 28)
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(barColor.opacity(0.85))
                                .frame(height: max(2, 28 * CGFloat(min(1, max(0, usage)))))
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            if pCount > 0 && eCount > 0 {
                HStack(spacing: 10) {
                    Label("\(eCount) Efficiency", systemImage: "circle.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.teal)
                    Label("\(pCount) Performance", systemImage: "circle.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color.accentColor)
                }
                .labelStyle(.titleAndIcon)
            }
        }
    }
}

struct ProcessRow: View {
    let process: ProcessUsage
    let primaryMetric: MetricDomain

    var body: some View {
        HStack(spacing: 8) {
            Text(process.name)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(process.name)
                .layoutPriority(-1)
            Spacer(minLength: 6)
            if primaryMetric == .cpu {
                Text(String(format: "%.1f%%", process.cpuPercent))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(process.cpuPercent >= 80 ? HealthLevel.attention.accentColor : .primary)
                Text(StatuFormat.bytes(process.memoryBytes, decimals: 0))
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 52, alignment: .trailing)
            } else {
                Text(StatuFormat.bytes(process.memoryBytes, decimals: 1))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(String(format: "%.0f%%", process.cpuPercent))
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 40, alignment: .trailing)
            }
        }
        .padding(.vertical, 2)
    }
}

struct KeyValuePill: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
