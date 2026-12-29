import AppKit
import StatuCore
import SwiftUI

struct DashboardView: View {
    let modes: AppModes
    @State private var arranging = false
    @State private var editingModes = false
    let monitor: SystemMonitor
    let preferences: Preferences
    let onQuit: () -> Void

    @State private var inspectedCard: MetricDomain?
    @State private var showSettings = false

    private var snap: TelemetrySnapshot { monitor.snapshot }
    private var health: HealthReport { monitor.health }

    var body: some View {
        VStack(spacing: 10) {
            headerSection

            if showSettings {
                settingsPanel
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else {
                AppModeBar(modes: modes, editing: $editingModes, arranging: $arranging)
                if arranging { WindowPanel(tools: modes.windows, modes: modes) }
            }
            if !showSettings && !editingModes && !arranging {
                if health.issues.count > 1 {
                    secondaryAlertsStrip
                }

                bentoGrid

                if let selected = inspectedCard {
                    inspectorDrawer(for: selected)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                utilityStrips
            }

            footerBar
        }
        .padding(14)
        .frame(width: 384)
        .animation(.snappy(duration: 0.18), value: inspectedCard)
        .animation(.snappy(duration: 0.18), value: showSettings)
    }

    // MARK: - Hero Health Banner

    private var headerSection: some View {
        HStack(spacing: 11) {
            HealthBadgeRing(level: health.level)

            VStack(alignment: .leading, spacing: 2) {
                Text(health.headline)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(health.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button {
                showSettings.toggle()
            } label: {
                Image(systemName: showSettings ? "xmark" : "slider.horizontal.3")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help(showSettings ? "Close Settings" : "Settings")
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    health.level == .ok
                        ? Color.primary.opacity(0.04)
                        : health.level.accentColor.opacity(0.11)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    health.level == .ok
                        ? Color.primary.opacity(0.07)
                        : health.level.accentColor.opacity(0.30),
                    lineWidth: 0.75
                )
        )
    }

    private var secondaryAlertsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(health.issues) { issue in
                    Button {
                        inspectedCard = cardDomain(for: issue.domain)
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(issue.level.accentColor)
                                .frame(width: 6, height: 6)
                            Text(issue.shortTag)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(issue.level.accentColor)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(issue.level.accentColor.opacity(0.14))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 2×2 Bento Metric Grid

    private var bentoGrid: some View {
        let columns = [
            GridItem(.flexible(), spacing: 8),
            GridItem(.flexible(), spacing: 8)
        ]

        return LazyVGrid(columns: columns, spacing: 8) {
            cpuCard
            memoryCard
            gpuThermalCard
            storageCard
        }
    }

    private var cpuCard: some View {
        let level = health.level(for: .cpu)
        let coresText: String = if snap.cpu.performanceCoreCount > 0 && snap.cpu.efficiencyCoreCount > 0 {
            "\(snap.cpu.performanceCoreCount)P+\(snap.cpu.efficiencyCoreCount)E"
        } else {
            "\(snap.cpu.logicalCoreCount) cores"
        }

        return MetricCard(
            title: "CPU",
            value: StatuFormat.percent(snap.cpu.total),
            badge: coresText,
            subtitle: String(format: "Load %.2f · Sys %@", snap.cpu.loadAverage.one, StatuFormat.percent(snap.cpu.system)),
            level: level,
            isSelected: inspectedCard == .cpu,
            action: { toggleInspect(.cpu) }
        ) {
            SparklineView(
                values: monitor.histories.cpu,
                tint: level == .ok ? Color.accentColor : level.accentColor
            )
        }
    }

    private var memoryCard: some View {
        let level = health.level(for: .memory)
        let usedStr = StatuFormat.bytes(snap.memory.usedBytes, decimals: 1)
        let totalStr = StatuFormat.bytes(snap.memory.totalBytes, decimals: 0)
        let swapSub = snap.memory.swapUsedBytes > 0
            ? "Swap \(StatuFormat.bytes(snap.memory.swapUsedBytes)) · \(totalStr)"
            : "No swap · \(totalStr) total"

        return MetricCard(
            title: "Memory",
            value: usedStr,
            badge: snap.memory.pressure.label,
            subtitle: swapSub,
            level: level,
            isSelected: inspectedCard == .memory,
            action: { toggleInspect(.memory) }
        ) {
            VStack(spacing: 5) {
                SparklineView(
                    values: monitor.histories.memory,
                    tint: level == .ok ? Color.indigo : level.accentColor
                )
                .frame(height: 12)
                MemoryBreakdownBar(memory: snap.memory)
            }
        }
    }

    private var gpuThermalCard: some View {
        let thermalLevel = health.level(for: .thermal)
        let gpuLevel = health.level(for: .gpu)
        let level = max(thermalLevel, gpuLevel)

        let tempBadge: String = if let c = snap.thermal.cpuTemperatureC {
            StatuFormat.temperature(c, useFahrenheit: preferences.useFahrenheit)
        } else {
            snap.thermal.state.label
        }

        var footerParts: [String] = []
        if snap.thermal.maxFanRPM > 0 {
            footerParts.append("\(snap.thermal.maxFanRPM) RPM")
        } else if !snap.thermal.fanRPMs.isEmpty {
            footerParts.append("Fans silent")
        } else {
            footerParts.append(snap.thermal.state.label)
        }
        if let watts = snap.thermal.systemPowerWatts {
            footerParts.append("System \(StatuFormat.watts(watts))")
        }

        return MetricCard(
            title: "GPU & Heat",
            value: StatuFormat.percent(snap.gpu.utilization),
            badge: tempBadge,
            subtitle: footerParts.joined(separator: " · "),
            level: level,
            isSelected: inspectedCard == .gpu,
            action: { toggleInspect(.gpu) }
        ) {
            SparklineView(
                values: monitor.histories.gpu,
                tint: level == .ok ? Color.teal : level.accentColor
            )
        }
    }

    private var storageCard: some View {
        let level = health.level(for: .storage)
        let activeIO = snap.storage.readBytesPerSec + snap.storage.writeBytesPerSec
        let ioSubtitle = activeIO >= 1024
            ? "R \(StatuFormat.compactRate(snap.storage.readBytesPerSec)) · W \(StatuFormat.compactRate(snap.storage.writeBytesPerSec))"
            : "\(StatuFormat.percent(snap.storage.usedRatio)) of \(StatuFormat.bytes(snap.storage.totalBytes, decimals: 0))"

        return MetricCard(
            title: "Storage",
            value: "\(StatuFormat.bytes(snap.storage.availableBytes, decimals: 0)) free",
            badge: StatuFormat.percent(snap.storage.usedRatio),
            subtitle: ioSubtitle,
            level: level,
            isSelected: inspectedCard == .storage,
            action: { toggleInspect(.storage) }
        ) {
            VStack(spacing: 6) {
                Spacer(minLength: 0)
                StorageUsageBar(
                    ratio: snap.storage.usedRatio,
                    tint: level == .ok ? Color.accentColor : level.accentColor
                )
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Expandable Inspector Drawer

    @ViewBuilder
    private func inspectorDrawer(for domain: MetricDomain) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(inspectorTitle(for: domain))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Button {
                    inspectedCard = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }

            switch domain {
            case .cpu:
                if !snap.cpu.perCore.isEmpty {
                    CoreBarsView(
                        perCore: snap.cpu.perCore,
                        pCount: snap.cpu.performanceCoreCount,
                        eCount: snap.cpu.efficiencyCoreCount
                    )
                }
                HStack(spacing: 8) {
                    KeyValuePill(label: "User", value: StatuFormat.percent(snap.cpu.user))
                    KeyValuePill(label: "System", value: StatuFormat.percent(snap.cpu.system))
                    KeyValuePill(label: "Idle", value: StatuFormat.percent(snap.cpu.idle))
                    KeyValuePill(
                        label: "Load 1/5/15",
                        value: String(format: "%.1f / %.1f / %.1f", snap.cpu.loadAverage.one, snap.cpu.loadAverage.five, snap.cpu.loadAverage.fifteen)
                    )
                    .fixedSize()
                }
                processListSection(title: "Top CPU Processes", processes: snap.topCPUProcesses, domain: .cpu)

            case .memory:
                HStack(spacing: 8) {
                    KeyValuePill(label: "App", value: StatuFormat.bytes(snap.memory.appBytes))
                    KeyValuePill(label: "Wired", value: StatuFormat.bytes(snap.memory.wiredBytes))
                    KeyValuePill(label: "Compressed", value: StatuFormat.bytes(snap.memory.compressedBytes))
                    KeyValuePill(label: "Cached", value: StatuFormat.bytes(snap.memory.cachedBytes))
                }
                processListSection(title: "Top Memory Processes", processes: snap.topMemoryProcesses, domain: .memory)

            case .gpu, .thermal:
                HStack(spacing: 8) {
                    KeyValuePill(label: "Renderer", value: StatuFormat.percent(snap.gpu.rendererUtilization))
                    KeyValuePill(label: "Tiler", value: StatuFormat.percent(snap.gpu.tilerUtilization))
                    KeyValuePill(label: "GPU Mem", value: StatuFormat.bytes(snap.gpu.inUseMemoryBytes))
                }
                HStack(spacing: 8) {
                    KeyValuePill(
                        label: "CPU Die",
                        value: snap.thermal.cpuTemperatureC.map { StatuFormat.temperature($0, useFahrenheit: preferences.useFahrenheit) } ?? "—"
                    )
                    KeyValuePill(
                        label: "GPU Die",
                        value: snap.thermal.gpuTemperatureC.map { StatuFormat.temperature($0, useFahrenheit: preferences.useFahrenheit) } ?? "—"
                    )
                    KeyValuePill(
                        label: "System",
                        value: snap.thermal.systemPowerWatts.map(StatuFormat.watts) ?? "—"
                    )
                    KeyValuePill(
                        label: "Fans",
                        value: snap.thermal.fanRPMs.isEmpty
                            ? "Fanless"
                            : (snap.thermal.maxFanRPM == 0 ? "0 RPM" : snap.thermal.fanRPMs.map { "\($0)" }.joined(separator: "/"))
                    )
                }

            case .storage:
                HStack(spacing: 8) {
                    KeyValuePill(label: "Total", value: StatuFormat.bytes(snap.storage.totalBytes, decimals: 0))
                    KeyValuePill(label: "Used", value: StatuFormat.bytes(snap.storage.usedBytes, decimals: 0))
                    KeyValuePill(label: "Read", value: StatuFormat.rate(snap.storage.readBytesPerSec))
                    KeyValuePill(label: "Write", value: StatuFormat.rate(snap.storage.writeBytesPerSec))
                }
                SparklineView(values: monitor.histories.diskIO, tint: Color.accentColor)
                    .frame(height: 28)

            default:
                EmptyView()
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
        )
    }

    @ViewBuilder
    private func processListSection(title: String, processes: [ProcessUsage], domain: MetricDomain) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            if processes.isEmpty {
                Text("Sampling active processes…")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 2)
            } else {
                ForEach(processes.prefix(4)) { proc in
                    ProcessRow(process: proc, primaryMetric: domain)
                }
            }
        }
    }

    // MARK: - Utility Strips (Network & Battery)

    private var utilityStrips: some View {
        VStack(spacing: 6) {
            networkStrip
            if let battery = snap.battery {
                batteryStrip(battery)
            }
        }
    }

    private var networkStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: snap.network.interfaceKind.symbolName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(snap.network.isConnected ? Color.accentColor : Color.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(snap.network.interfaceKind.label)
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(snap.network.interfaceName)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Text(snap.network.isConnected ? (snap.network.localIP ?? "Connected") : "No active network")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 2) {
                Label(StatuFormat.rate(snap.network.downloadBytesPerSec), systemImage: "arrow.down")
                Label(StatuFormat.rate(snap.network.uploadBytesPerSec), systemImage: "arrow.up")
                    .foregroundStyle(.secondary)
            }
            .labelStyle(.titleAndIcon)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .fixedSize()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    private func batteryStrip(_ battery: BatterySample) -> some View {
        let level = health.level(for: .battery)
        let stateText: String = {
            if battery.isCharging {
                let eta = battery.timeRemainingMinutes.map { " · \(StatuFormat.durationMinutes($0)) to full" } ?? ""
                return "Charging\(eta)"
            }
            if battery.isPluggedIn {
                return battery.isCharged ? "Plugged in · Full" : "Plugged in · On hold"
            }
            let eta = battery.timeRemainingMinutes.map { " · \(StatuFormat.durationMinutes($0)) left" } ?? ""
            return "On battery\(eta)"
        }()

        var healthMeta: [String] = []
        if let h = battery.healthPercent { healthMeta.append("Health \(h)%") }
        if let c = battery.cycleCount { healthMeta.append("\(c) cycles") }

        if let t = battery.temperatureC {
            healthMeta.append(StatuFormat.temperature(t, useFahrenheit: preferences.useFahrenheit))
        }

        return HStack(spacing: 8) {
            Image(systemName: batterySymbol(battery))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(level == .ok ? (battery.isCharging ? HealthLevel.ok.accentColor : .primary) : level.accentColor)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text("\(battery.percent)%  \(stateText)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                if !healthMeta.isEmpty {
                    Text(healthMeta.joined(separator: " · "))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            if battery.isPluggedIn {
                Grid(alignment: .trailing, horizontalSpacing: 6, verticalSpacing: 2) {
                    GridRow {
                        Text("Charge").foregroundStyle(.secondary)
                        Text(battery.chargingPowerWatts.map(StatuFormat.watts) ?? "—")
                            .foregroundStyle(battery.isCharging ? HealthLevel.ok.accentColor : Color.primary)
                    }
                    GridRow {
                        Text("Input")
                        Text(battery.inputPowerWatts.map(StatuFormat.watts) ?? "—")
                    }
                    .foregroundStyle(.secondary)
                }
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .fixedSize()
                .help("Charge is power going into the battery. Input is total power drawn from the adapter.")
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(level == .ok ? Color.primary.opacity(0.04) : level.accentColor.opacity(0.11))
        )
    }

    // MARK: - Inline Settings Panel

    private var settingsPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Menu Bar Style")
                    .font(.system(size: 11.5, weight: .semibold))

                HStack(spacing: 5) {
                    ForEach(MenuBarMode.allCases) { mode in
                        Button {
                            preferences.menuBarMode = mode
                        } label: {
                            Text(mode.title)
                                .font(.system(size: 11, weight: preferences.menuBarMode == mode ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(preferences.menuBarMode == mode ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            preferences.menuBarMode == mode ? Color.accentColor.opacity(0.6) : Color.clear,
                                            lineWidth: 1
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text(preferences.menuBarMode.description)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Text("Temperature Unit")
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
                Picker("", selection: Binding(
                    get: { preferences.useFahrenheit },
                    set: { preferences.useFahrenheit = $0 }
                )) {
                    Text("°C").tag(false)
                    Text("°F").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 90)
            }

            Toggle(isOn: Binding(
                get: { preferences.launchAtLogin },
                set: { preferences.launchAtLogin = $0 }
            )) {
                Text("Launch Statu at Login")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Divider()

            HStack {
                Text(snap.machineName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Up \(StatuFormat.uptime(snap.uptimeSeconds))")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            } label: {
                Label("Activity Monitor", systemImage: "waveform.path.ecg")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if snap.selfFootprint.memoryBytes > 0 {
                Text(String(
                    format: "Statu %.1f%% · %@",
                    snap.selfFootprint.cpuPercent,
                    StatuFormat.bytes(snap.selfFootprint.memoryBytes, decimals: 0)
                ))
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .help("Statu's own live CPU and physical memory footprint")
            }

            Button {
                onQuit()
            } label: {
                Text("Quit")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Helpers

    private func toggleInspect(_ domain: MetricDomain) {
        inspectedCard = (inspectedCard == domain) ? nil : domain
    }

    private func cardDomain(for domain: MetricDomain) -> MetricDomain {
        domain == .thermal ? .gpu : domain
    }

    private func inspectorTitle(for domain: MetricDomain) -> String {
        switch domain {
        case .cpu: "CPU Breakdown"
        case .memory: "Memory Breakdown"
        case .gpu, .thermal: "\(snap.gpu.name) & Thermals"
        case .storage: "Storage & Disk I/O"
        default: domain.title
        }
    }

    private func batterySymbol(_ battery: BatterySample) -> String {
        if battery.isCharging { return "battery.100percent.bolt" }
        switch battery.percent {
        case 85...100: return "battery.100percent"
        case 60..<85: return "battery.75percent"
        case 35..<60: return "battery.50percent"
        case 15..<35: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
}
