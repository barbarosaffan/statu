import AppKit
import SwiftUI
import StatuCore

@MainActor @Observable
final class AppModes {
    let windows = WindowTools()
    var windowIDs: Set<String> {
        let ids = Set(profile.routine.keys)
        return lite ? profile.lite.intersection(ids) : ids
    }

    private(set) var profile: AppProfile {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(profile), forKey: "appProfiles") }
    }
    private(set) var lite = UserDefaults.standard.bool(forKey: "liteSelected")
    private(set) var busy = false
    private(set) var message = ""

    init() {
        let data = UserDefaults.standard.data(forKey: "appProfiles") ?? Data()
        profile = (try? JSONDecoder().decode(AppProfile.self, from: data))
            ?? AppProfile(routine: [:], lite: [])
    }

    private var apps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != "com.apple.finder"
                && $0.bundleIdentifier != Bundle.main.bundleIdentifier && !$0.isTerminated
        }
    }

    func capture() {
        var names = [String: String]()
        for app in apps {
            if let id = app.bundleIdentifier, id != AppProfile.systemSettings { names[id] = app.localizedName ?? id }
        }
        guard !names.isEmpty else { return }
        let keep = profile.lite.union(Set(names.keys).subtracting(profile.routine.keys))
        profile = AppProfile(routine: names, lite: keep.intersection(names.keys))
        lite = false
        UserDefaults.standard.set(false, forKey: "liteSelected")
        message = ""
    }

    func setKept(_ id: String, _ kept: Bool) {
        if kept { profile.lite.insert(id) } else { profile.lite.remove(id) }
        message = ""
    }

    private func changes(_ target: Bool) -> (open: [String], quit: [String]) {
        profile.changes(forLite: target, running: Set(apps.compactMap(\.bundleIdentifier)))
    }

    func restoreLayout() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        windows.feedback = await windows.restore(lite, ids: windowIDs)
    }

    func apply(_ target: Bool) {
        guard !busy, !profile.routine.isEmpty else { return }
        busy = true
        message = ""
        let plan = changes(target)
        Task {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            for id in plan.open {
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
            }
            for app in apps where plan.quit.contains(app.bundleIdentifier ?? "") {
                app.terminate()
            }
            for _ in 0..<20 {
                let pending = changes(target)
                if pending.open.isEmpty && pending.quit.isEmpty { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            let remaining = changes(target)
            let names = (remaining.open + remaining.quit).map {
                profile.routine[$0] ?? ($0 == AppProfile.systemSettings ? "System Settings" : $0)
            }
            if !names.isEmpty { message = "Check apps · " + names.joined(separator: ", ") }
            lite = target
            UserDefaults.standard.set(target, forKey: "liteSelected")
            let result = await windows.restore(target, ids: windowIDs)
            if !result.isEmpty { message = [message, result].filter { !$0.isEmpty }.joined(separator: " · ") }
            busy = false
        }
    }
}

struct AppModeBar: View {
    let modes: AppModes
    @Binding var editing: Bool
    @Binding var arranging: Bool
    @State private var replacing = false

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Label("Apps", systemImage: "square.grid.2x2").font(.callout.weight(.medium))
                Spacer()
                if modes.busy { ProgressView().controlSize(.small) }
                ForEach([false, true], id: \.self) { lite in
                    Button {
                        modes.apply(lite)
                    } label: {
                        Label(lite ? "Lite" : "Routine", systemImage: lite ? "leaf" : "desktopcomputer")
                    }
                    .buttonStyle(.bordered)
                    .tint(modes.lite == lite ? Color.accentColor : Color.secondary)
                    .disabled(modes.profile.routine.isEmpty)
                    .help("Apply again to retry. Option-click Statu to switch modes.")
                }
                Button {
                    editing = false
                    arranging.toggle()
                } label: {
                    Image(systemName: arranging ? "xmark.circle" : "rectangle.split.2x1")
                }.buttonStyle(.plain).help("Window layouts").accessibilityLabel("Window layouts")
                Button { arranging = false; editing.toggle() } label: {
                    Image(systemName: editing ? "xmark.circle" : "ellipsis.circle")
                }.buttonStyle(.plain).help("Edit app modes")
            }
            if !modes.message.isEmpty {
                Text(modes.message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if editing {
                Divider()
                Text("Keep open in Lite").font(.headline)
                Text("Lite asks unchecked apps and System Settings to quit. Routine opens all listed apps.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(modes.profile.routine.keys.sorted {
                            modes.profile.routine[$0, default: ""] < modes.profile.routine[$1, default: ""]
                        }, id: \.self) { id in
                            Toggle(modes.profile.routine[id] ?? id, isOn: Binding(
                                get: { modes.profile.lite.contains(id) },
                                set: { modes.setKept(id, $0) }
                            )).toggleStyle(.checkbox)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 310)
                Button("Save open apps as Routine…") { replacing = true }
                    .confirmationDialog("Replace Routine with currently open apps?", isPresented: $replacing) {
                        Button("Replace Routine") { modes.capture() }
                    }
                Text("Option-click the menu bar icon to switch.").font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(modes.busy)
    }
}
