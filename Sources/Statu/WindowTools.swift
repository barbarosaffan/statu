import AppKit
import StatuCore
import SwiftUI

@MainActor
private extension NSScreen {
    var workArea: CGRect {
        let frame = visibleFrame
        return CGRect(x: frame.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - frame.maxY,
                      width: frame.width, height: frame.height)
    }
    var number: UInt32 { (deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
}

@MainActor
struct ManagedWindow {
    let element: AXUIElement
    let frame: CGRect
    let screen: NSScreen

    private static func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, key as CFString, &value)
        return value
    }

    private static func bounds(_ window: AXUIElement) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let p = read(window, "AXPosition"), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = read(window, "AXSize"), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func reopenChatIfWindowless() async {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: AppProfile.chatGPT)
            .first(where: { $0.activationPolicy == .regular && $0.isFinishedLaunching && !$0.isTerminated }),
              let url = app.bundleURL else { return }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.5)
        // AXWindows can be empty on another Space even when AXMainWindow exists.
        guard read(ax, "AXMainWindow") == nil, read(ax, "AXFocusedWindow") == nil,
              let windows = read(ax, "AXWindows") as? [AXUIElement], windows.isEmpty else { return }
        let previous = NSWorkspace.shared.frontmostApplication
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        // Returning focus too early can cancel creation of the main window.
        for _ in 0..<20 {
            if ManagedWindow(app) != nil || app.isTerminated { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if app.isActive, previous != app { previous?.activate() }
    }

    init?(_ app: NSRunningApplication) {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.25)
        guard let raw = Self.read(ax, "AXMainWindow") ?? Self.read(ax, "AXFocusedWindow"),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let window = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.25)
        guard Self.read(window, "AXSubrole") as? String == "AXStandardWindow",
              Self.read(window, "AXMinimized") as? Bool != true,
              Self.read(window, "AXFullScreen") as? Bool != true,
              let rect = Self.bounds(window) else { return nil }
        func overlap(_ screen: NSScreen) -> CGFloat {
            let part = screen.workArea.intersection(rect)
            return part.width * part.height
        }
        guard let display = NSScreen.screens.max(by: { overlap($0) < overlap($1) }) else { return nil }
        element = window
        frame = rect
        screen = display
    }

    var placement: SavedWindowFrame {
        SavedWindowFrame(frame: frame, area: screen.workArea, display: screen.number)
    }

    func restore(_ saved: SavedWindowFrame) -> Bool {
        let target = NSScreen.screens.first { $0.number == saved.display } ?? screen
        return move(saved.frame(in: target.workArea))
    }

    func snap(_ preset: WindowPreset) -> Bool {
        move(preset.frame(in: screen.workArea, current: frame))
    }

    private func move(_ target: CGRect) -> Bool {
        var point = CGPoint(x: target.minX.rounded(), y: target.minY.rounded())
        var size = CGSize(width: target.width.rounded(), height: target.height.rounded())
        guard let p = AXValueCreate(.cgPoint, &point), let s = AXValueCreate(.cgSize, &size) else { return false }
        AXUIElementSetAttributeValue(element, "AXPosition" as CFString, p)
        AXUIElementSetAttributeValue(element, "AXSize" as CFString, s)
        AXUIElementSetAttributeValue(element, "AXPosition" as CFString, p)
        guard let actual = Self.bounds(element) else { return false }
        return abs(actual.minX-point.x) < 2 && abs(actual.minY-point.y) < 2 &&
            abs(actual.width-size.width) < 2 && abs(actual.height-size.height) < 2
    }
}

@MainActor @Observable
final class WindowTools {
    var trusted = AXIsProcessTrusted()
    var apps: [NSRunningApplication] = []
    var selected: pid_t = 0
    var feedback = ""
    private var layouts = (try? JSONDecoder().decode([String: [String: SavedWindowFrame]].self,
        from: UserDefaults.standard.data(forKey: "windowLayouts") ?? Data())) ?? [:]

    func refresh() {
        trusted = AXIsProcessTrusted()
        apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        selected = apps.first { $0.processIdentifier == front }?.processIdentifier ?? apps.first?.processIdentifier ?? 0
        feedback = ""
    }

    func snap(_ preset: WindowPreset) {
        guard let app = apps.first(where: { $0.processIdentifier == selected && !$0.isTerminated }),
              let window = ManagedWindow(app) else { feedback = "Open a standard window outside full screen."; return }
        feedback = window.snap(preset) ? preset.rawValue + " applied" : "App limited the size or position."
    }

    func key(_ lite: Bool) -> String { lite ? "Lite" : "Routine" }
    func count(_ lite: Bool) -> Int { layouts[key(lite)]?.count ?? 0 }

    func save(_ lite: Bool, ids: Set<String>) {
        var result = [String: SavedWindowFrame]()
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, ids.contains(id), app.activationPolicy == .regular,
                  let window = ManagedWindow(app) else { continue }
            result[id] = window.placement
        }
        if result.isEmpty { feedback = "No eligible windows. Previous layout kept."; return }
        layouts[key(lite)] = result
        persist()
        feedback = "Saved \(result.count) windows · \(key(lite))"
    }

    func clear(_ lite: Bool) {
        layouts[key(lite)] = nil
        persist()
        feedback = "Layout removed"
    }

    private func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(layouts), forKey: "windowLayouts")
    }

    func restore(_ lite: Bool, ids: Set<String>) async -> String {
        guard var pending = layouts[key(lite)]?.filter({ ids.contains($0.key) }), !pending.isEmpty else { return "" }
        guard AXIsProcessTrusted() else { return "Allow Accessibility for window layouts." }
        let total = pending.count
        var limited = 0
        let attempts = !lite && pending[AppProfile.chatGPT] != nil ? 20 : 6
        for attempt in 0..<attempts {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(400)) }
            for app in NSWorkspace.shared.runningApplications {
                guard let id = app.bundleIdentifier, let saved = pending[id], app.activationPolicy == .regular,
                      let window = ManagedWindow(app) else { continue }
                if !window.restore(saved) { limited += 1 }
                pending[id] = nil
            }
            if pending.isEmpty { break }
            if AppProfile.shouldReopenChat(lite: lite, pending: Set(pending.keys), attempt: attempt) {
                await ManagedWindow.reopenChatIfWindowless()
            }
            if attempt >= 5 && pending[AppProfile.chatGPT] == nil { break }
        }
        return "Restored \(total - pending.count - limited)/\(total) · \(pending.count) unavailable · \(limited) limited"
    }
}

struct WindowPanel: View {
    @Bindable var tools: WindowTools
    let modes: AppModes
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 10) {
            if tools.trusted {
                Picker("Window", selection: $tools.selected) {
                    ForEach(tools.apps, id: \.processIdentifier) { app in
                        Text(app.localizedName ?? "App").tag(app.processIdentifier)
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                    ForEach(WindowPreset.allCases, id: \.self) { preset in
                        Button { tools.snap(preset) } label: {
                            Text(preset.rawValue).font(.caption).frame(maxWidth: .infinity)
                        }.controlSize(.small)
                    }
                }
                Divider()
                Text("\(tools.key(modes.lite)) layout · \(tools.count(modes.lite)) saved").font(.headline)
                Text("Save one main window per profile app. Switching to this mode restores its layout automatically.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Save layout") {
                        if tools.count(modes.lite) > 0 { confirming = true }
                        else { tools.save(modes.lite, ids: modes.windowIDs) }
                    }.confirmationDialog("Replace saved layout?", isPresented: $confirming) {
                        Button("Replace") { tools.save(modes.lite, ids: modes.windowIDs) }
                    }
                    Button("Restore") {
                        Task { await modes.restoreLayout() }
                    }.disabled(tools.count(modes.lite) == 0)
                    Button("Clear") { tools.clear(modes.lite) }.disabled(tools.count(modes.lite) == 0)
                }
                Text(tools.feedback).font(.caption)
            } else {
                Text("Allow Statu in Privacy & Security → Accessibility, then reopen this panel.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Accessibility Settings") {
                    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                    _ = AXIsProcessTrustedWithOptions(options)
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }.disabled(modes.busy)
    }
}
