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

/// macOS has no public API for desktops. These SkyLight calls work with SIP on; if one disappears, layouts keep their old behavior.
@MainActor
enum Desktops {
    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }
    private static let connection = symbol("SLSMainConnectionID", (@convention(c) () -> Int32).self)?() ?? 0
    private static let copyAll = symbol("SLSCopyManagedDisplaySpaces",
        (@convention(c) (Int32) -> Unmanaged<CFArray>?).self)
    private static let copyForWindows = symbol("SLSCopySpacesForWindows",
        (@convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?).self)
    private static let assignProcess = symbol("SLSProcessAssignToSpace",
        (@convention(c) (Int32, Int32, UInt64) -> Int32).self)
    private static let windowID = symbol("_AXUIElementGetWindow",
        (@convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError).self)

    /// Space IDs in Mission Control order, without full-screen spaces.
    private static var ids: [UInt64] {
        let displays = copyAll?(connection)?.takeRetainedValue() as? [[String: Any]] ?? []
        return displays.flatMap { $0["Spaces"] as? [[String: Any]] ?? [] }
            .filter { ($0["type"] as? NSNumber)?.intValue == 0 }
            .compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
    }

    static var count: Int { ids.count }

    static func number(of window: AXUIElement) -> Int? {
        var id: UInt32 = 0
        guard windowID?(window, &id) == .success,
              let spaces = copyForWindows?(connection, 7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber],
              spaces.count == 1 else { return nil }
        return ids.firstIndex(of: spaces[0].uint64Value).map { $0 + 1 }
    }

    /// Moves every window of the app, including ones it opens later. The call reports success even when
    /// nothing moved, so check `number(of:)` afterwards.
    static func assign(_ app: NSRunningApplication, to number: Int) {
        let ids = ids
        guard ids.indices.contains(number - 1) else { return }
        _ = assignProcess?(connection, app.processIdentifier, ids[number - 1])
    }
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
        SavedWindowFrame(frame: frame, area: screen.workArea, display: screen.number,
                         desktop: Desktops.number(of: element))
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
    var selected: pid_t = 0 { didSet { desktop = selectedWindow.flatMap { Desktops.number(of: $0.element) } ?? 0 } }
    private(set) var desktop = 0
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

    private var selectedApp: NSRunningApplication? {
        apps.first { $0.processIdentifier == selected && !$0.isTerminated }
    }
    private var selectedWindow: ManagedWindow? { selectedApp.flatMap { ManagedWindow($0) } }

    func move(to number: Int) async {
        guard let app = selectedApp, let window = selectedWindow else {
            feedback = "Open a standard window outside full screen."; return
        }
        Desktops.assign(app, to: number)
        try? await Task.sleep(for: .milliseconds(400))
        let actual = Desktops.number(of: window.element)
        if app.processIdentifier == selected { desktop = actual ?? 0 }
        feedback = actual == number ? "Moved to Desktop \(number)" : "macOS did not move this app."
    }

    func snap(_ preset: WindowPreset) {
        guard let window = selectedWindow else { feedback = "Open a standard window outside full screen."; return }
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
        var assigned = Set<String>()
        var placed: [(window: AXUIElement, desktop: Int)] = []
        let attempts = !lite && pending[AppProfile.chatGPT] != nil ? 20 : 6
        for attempt in 0..<attempts {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(400)) }
            for app in NSWorkspace.shared.runningApplications {
                guard let id = app.bundleIdentifier, let saved = pending[id], app.activationPolicy == .regular else { continue }
                // Assign before the window exists so slow apps open on the right desktop.
                if let desktop = saved.desktop, assigned.insert(id).inserted { Desktops.assign(app, to: desktop) }
                guard let window = ManagedWindow(app) else { continue }
                if let desktop = saved.desktop { placed.append((window.element, desktop)) }
                if !window.restore(saved) { limited += 1 }
                pending[id] = nil
            }
            if pending.isEmpty { break }
            if AppProfile.shouldReopenChat(lite: lite, pending: Set(pending.keys), attempt: attempt) {
                await ManagedWindow.reopenChatIfWindowless()
            }
            if attempt >= 5 && pending[AppProfile.chatGPT] == nil { break }
        }
        if !placed.isEmpty { try? await Task.sleep(for: .milliseconds(400)) }
        let astray = placed.filter { Desktops.number(of: $0.window) != $0.desktop }.count
        return "Restored \(total - pending.count - limited)/\(total) · \(pending.count) unavailable · \(limited) limited"
            + (astray > 0 ? " · \(astray) not on saved desktop" : "")
    }
}

struct WindowPanel: View {
    @Bindable var tools: WindowTools
    let modes: AppModes
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 10) {
            if tools.trusted {
                HStack {
                    Picker("Window", selection: $tools.selected) {
                        ForEach(tools.apps, id: \.processIdentifier) { app in
                            Text(app.localizedName ?? "App").tag(app.processIdentifier)
                        }
                    }
                    if tools.desktop > 0 {
                        Picker("Desktop", selection: Binding(
                            get: { tools.desktop }, set: { number in Task { await tools.move(to: number) } }
                        )) {
                            ForEach(1...max(Desktops.count, tools.desktop), id: \.self) { Text("Desktop \($0)").tag($0) }
                        }.labelsHidden().fixedSize()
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
                Text("Saves each profile app’s main window and its desktop. Switching to this mode restores both.")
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
