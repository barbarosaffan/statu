import Foundation
import Observation
import ServiceManagement

enum MenuBarMode: String, CaseIterable, Identifiable {
    case adaptive
    case minimal
    case vitals
    case full

    var id: String { rawValue }

    var title: String {
        switch self {
        case .adaptive: "Adaptive"
        case .minimal: "Minimal"
        case .vitals: "Vitals"
        case .full: "Full"
        }
    }

    var description: String {
        switch self {
        case .adaptive: "Quiet green dot when OK; surfaces the culprit label only when attention is needed."
        case .minimal: "Always just the compact status indicator with zero menu bar text."
        case .vitals: "Status indicator with compact CPU and Memory percentages."
        case .full: "Status indicator with CPU, Memory, and live network download rate."
        }
    }
}

@MainActor
@Observable
final class Preferences {
    private enum Keys {
        static let menuBarMode = "statu.menuBarMode"
        static let useFahrenheit = "statu.useFahrenheit"
    }

    var menuBarMode: MenuBarMode {
        didSet {
            UserDefaults.standard.set(menuBarMode.rawValue, forKey: Keys.menuBarMode)
            onChange?()
        }
    }

    var useFahrenheit: Bool {
        didSet {
            UserDefaults.standard.set(useFahrenheit, forKey: Keys.useFahrenheit)
            onChange?()
        }
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                // Unbundled CLI binaries cannot register with SMAppService; ignore silently.
            }
        }
    }

    @ObservationIgnored
    var onChange: (() -> Void)?

    init() {
        let savedMode = UserDefaults.standard.string(forKey: Keys.menuBarMode)
        self.menuBarMode = savedMode.flatMap(MenuBarMode.init(rawValue:)) ?? .adaptive
        self.useFahrenheit = UserDefaults.standard.bool(forKey: Keys.useFahrenheit)
    }
}
