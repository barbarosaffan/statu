import AppKit
import StatuCore
import SwiftUI

/// Renders and caches crisp vector-drawn menu bar health glyphs (one per HealthLevel).
/// Distinct shapes + colors keep the indicator accessible for color-blind users too.
@MainActor
private enum MenuBarGlyphCache {
    private static var cache: [HealthLevel: NSImage] = [:]

    static func image(for level: HealthLevel) -> NSImage {
        if let cached = cache[level] { return cached }
        let img = render(level)
        cache[level] = img
        return img
    }

    private static func render(_ level: HealthLevel) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)

            switch level {
            case .ok:
                // Calm emerald core with a subtle concentric pulse halo.
                let emerald = NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)
                let haloRect = NSRect(x: center.x - 6.2, y: center.y - 6.2, width: 12.4, height: 12.4)
                let halo = NSBezierPath(ovalIn: haloRect)
                emerald.withAlphaComponent(0.28).setStroke()
                halo.lineWidth = 1.4
                halo.stroke()

                let coreRect = NSRect(x: center.x - 3.6, y: center.y - 3.6, width: 7.2, height: 7.2)
                emerald.setFill()
                NSBezierPath(ovalIn: coreRect).fill()

            case .attention:
                // Warm amber rounded diamond-halo + solid center for distinct silhouette.
                let amber = NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0)
                let outerRect = NSRect(x: center.x - 6.4, y: center.y - 6.4, width: 12.8, height: 12.8)
                let outer = NSBezierPath(roundedRect: outerRect, xRadius: 4.2, yRadius: 4.2)
                amber.withAlphaComponent(0.24).setFill()
                outer.fill()
                amber.withAlphaComponent(0.75).setStroke()
                outer.lineWidth = 1.3
                outer.stroke()

                let coreRect = NSRect(x: center.x - 3.1, y: center.y - 3.1, width: 6.2, height: 6.2)
                amber.setFill()
                NSBezierPath(ovalIn: coreRect).fill()

            case .critical:
                // Coral-red alert badge with crisp white exclamation mark (100% shape-accessible).
                let coral = NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)
                let badgeRect = NSRect(x: center.x - 6.5, y: center.y - 6.5, width: 13.0, height: 13.0)
                coral.setFill()
                NSBezierPath(ovalIn: badgeRect).fill()

                NSColor.white.setFill()
                let bar = NSBezierPath(
                    roundedRect: NSRect(x: center.x - 1.0, y: center.y - 0.6, width: 2.0, height: 4.8),
                    xRadius: 0.9,
                    yRadius: 0.9
                )
                bar.fill()
                let dot = NSBezierPath(ovalIn: NSRect(x: center.x - 1.05, y: center.y - 3.6, width: 2.1, height: 2.1))
                dot.fill()
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let modes = AppModes()
    private let monitor = SystemMonitor()
    private let preferences = Preferences()
    private var statusItem: NSStatusItem!
    private var popover: NSPopover?

    private var latestHealth: HealthReport = .initial
    private var latestSnapshot = TelemetrySnapshot()
    private var lastRenderedLevel: HealthLevel?
    private var lastRenderedTitle: String?

    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.isVisible = true
        if let button = statusItem.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Statu System Health")
        }

        renderMenuBar(health: .initial, snapshot: TelemetrySnapshot(), force: true)

        monitor.onStatusUpdate = { [weak self] health, snapshot in
            guard let self else { return }
            self.latestHealth = health
            self.latestSnapshot = snapshot
            self.renderMenuBar(health: health, snapshot: snapshot, force: false)
        }

        monitor.setUseFahrenheit(preferences.useFahrenheit)
        monitor.setMenuBarUpdateScope(menuBarUpdateScope(for: preferences.menuBarMode))

        preferences.onChange = { [weak self] in
            guard let self else { return }
            self.monitor.setUseFahrenheit(self.preferences.useFahrenheit)
            self.monitor.setMenuBarUpdateScope(self.menuBarUpdateScope(for: self.preferences.menuBarMode))
            self.renderMenuBar(health: self.latestHealth, snapshot: self.latestSnapshot, force: true)
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        sleepObserver = wsCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.monitor.pauseForSleep() }
        }
        wakeObserver = wsCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.monitor.resumeFromWake() }
        }

        monitor.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let sleepObserver { wsCenter.removeObserver(sleepObserver) }
        if let wakeObserver { wsCenter.removeObserver(wakeObserver) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let button = statusItem?.button, popover?.isShown != true {
            togglePopover(from: button)
        }
        return true
    }

    // MARK: - Menu Bar Interaction

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(from: sender)
            return
        }
        if event.type == .leftMouseUp && event.modifierFlags.contains(.option) && !modes.profile.routine.isEmpty {
            modes.apply(!modes.lite)
        } else if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            popover?.performClose(nil)
            showContextMenu(from: sender)
        } else {
            togglePopover(from: sender)
        }
    }

    private func togglePopover(from button: NSStatusBarButton) {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        modes.windows.refresh()
        let pop = popover ?? makePopover()
        self.popover = pop
        monitor.setLiveMode(true)
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
    }

    private func makePopover() -> NSPopover {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self

        let rootView = DashboardView(
            modes: modes,
            monitor: monitor,
            preferences: preferences,
            onQuit: { NSApp.terminate(nil) }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = .preferredContentSize
        pop.contentViewController = hosting
        return pop
    }

    func popoverDidClose(_ notification: Notification) {
        monitor.setLiveMode(false)
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        let statusTitle = latestHealth.level == .ok
            ? "✓ \(latestHealth.headline)"
            : "● \(latestHealth.headline)"
        let statusEntry = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusEntry.isEnabled = false
        menu.addItem(statusEntry)
        menu.addItem(.separator())

        let modeMenu = NSMenu()
        for mode in MenuBarMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(selectMenuBarMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (preferences.menuBarMode == mode) ? .on : .off
            modeMenu.addItem(item)
        }
        let modeRoot = NSMenuItem(title: "Menu Bar Style", action: nil, keyEquivalent: "")
        modeRoot.submenu = modeMenu
        menu.addItem(modeRoot)

        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = preferences.launchAtLogin ? .on : .off
        menu.addItem(loginItem)

        let amItem = NSMenuItem(title: "Open Activity Monitor", action: #selector(openActivityMonitor), keyEquivalent: "")
        amItem.target = self
        menu.addItem(amItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Statu", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func selectMenuBarMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = MenuBarMode(rawValue: raw) {
            preferences.menuBarMode = mode
        }
    }

    @objc private func toggleLaunchAtLogin() {
        preferences.launchAtLogin.toggle()
    }

    @objc private func openActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Dirty-Checked Menu Bar Rendering

    private func renderMenuBar(health: HealthReport, snapshot: TelemetrySnapshot, force: Bool) {
        let title = menuBarTitle(health: health, snapshot: snapshot)
        guard force || health.level != lastRenderedLevel || title != lastRenderedTitle else {
            return
        }
        lastRenderedLevel = health.level
        lastRenderedTitle = title

        guard let button = statusItem.button else { return }
        button.image = MenuBarGlyphCache.image(for: health.level)
        button.toolTip = "\(health.headline) — \(health.summary)"

        if title.isEmpty {
            button.attributedTitle = NSAttributedString(string: "")
        } else {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            let color: NSColor = switch health.level {
            case .ok: .labelColor
            case .attention: NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0)
            case .critical: NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)
            }
            button.attributedTitle = NSAttributedString(
                string: " \(title)",
                attributes: [.font: font, .foregroundColor: color]
            )
        }
    }

    private func menuBarUpdateScope(for mode: MenuBarMode) -> MenuBarUpdateScope {
        switch mode {
        case .adaptive, .minimal: .healthOnly
        case .vitals: .vitals
        case .full: .full
        }
    }

    private func menuBarTitle(health: HealthReport, snapshot: TelemetrySnapshot) -> String {
        switch preferences.menuBarMode {
        case .minimal:
            return ""
        case .adaptive:
            return health.menuBarTag ?? ""
        case .vitals:
            let cpu = StatuFormat.percent(snapshot.cpu.total)
            let mem = StatuFormat.percent(snapshot.memory.usedRatio)
            if let tag = health.menuBarTag {
                return "\(tag) · \(cpu)"
            }
            return "\(cpu) · \(mem)"
        case .full:
            let cpu = StatuFormat.percent(snapshot.cpu.total)
            let mem = StatuFormat.percent(snapshot.memory.usedRatio)
            let down = StatuFormat.compactRate(snapshot.network.downloadBytesPerSec)
            if let tag = health.menuBarTag {
                return "\(tag) · \(cpu) · ↓\(down)"
            }
            return "\(cpu) · \(mem) · ↓\(down)"
        }
    }
}

@main
struct StatuEntrypoint {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
