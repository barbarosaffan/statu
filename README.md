<div align="center">

# Statu

**Calm, health-first system monitor for macOS 27+.**

*Know at a glance whether your Mac is healthy — at **0.0% idle CPU** and **~11 MB RAM**.*

![macOS 27+](https://img.shields.io/badge/macOS-27%2B-000000?style=flat-square&logo=apple)
![Swift 6.4](https://img.shields.io/badge/Swift-6.4-F05138?style=flat-square&logo=swift&logoColor=white)
![Zero Dependencies](https://img.shields.io/badge/Dependencies-Zero-30D158?style=flat-square)
![Bundle Size](https://img.shields.io/badge/App%20Size-2.2%20MB-30D158?style=flat-square)

</div>

---

## Why Statu?

Most menu bar monitors fill half your notched menu bar with cryptic numbers (`RAM 82%`, `CPU 45%`) and wake the CPU every second to redraw graphs. Worse, raw numbers rarely tell you whether anything is actually wrong — macOS intentionally caches files in RAM, and a 2-second CPU burst while compiling is completely normal.

**Statu** flips the model:

- **Peace of mind first:** When everything is healthy, Statu stays whisper-quiet as a single green pulse indicator in your menu bar.
- **Signal over noise:** Only when a *real, sustained* bottleneck happens (kernel memory pressure, thermal throttling, low disk headroom, low battery, or sustained CPU/GPU saturation) does it turn amber/red and surface a 1-word culprit right next to the icon (`Memory`, `Hot`, `Disk 4G`, `CPU 94%`).
- **Built for minimal overhead:** Pure Mach, BSD, and IOKit syscalls with zero external dependencies and zero shell subprocesses (`ps`, `top`, `powermetrics`).

## Menu Bar Modes

Switch anytime from the popover settings or by right-clicking the menu bar icon:

| Mode | When Healthy | When Attention / Critical |
| :--- | :--- | :--- |
| **Adaptive** *(default)* | Quiet green pulse glyph | Amber / red badge + culprit tag (`Memory`, `Hot`, `Disk 4G`) |
| **Minimal** | Quiet green pulse glyph | Amber / red badge (no text) |
| **Vitals** | Glyph + `CPU% · RAM%` | Badge + culprit tag + `CPU%` |
| **Full** | Glyph + `CPU% · RAM% · ↓Net` | Badge + culprit tag + `CPU% · ↓Net` |

> Each health level uses both a distinct color and a distinct silhouette (circle halo → rounded diamond → `!` alert badge) for accessibility.

## App modes

Open the dashboard and use the ellipsis next to Apps to save the currently open regular apps as Routine. Check the apps to keep open in Lite. Newly captured apps default to checked. Lite also requests a normal quit from System Settings. New Routine captures exclude System Settings. Finder, Statu, background services and other unlisted apps stay untouched.

Click Routine or Lite to apply a profile, or Option-click the menu bar icon to toggle the last selection. Statu opens missing apps and requests normal quit for unchecked apps in Lite. Review any save prompts and reapply if needed. The selection records the last request. Statu does not continuously enforce it or prevent sleep.

### Window layouts

Click the split rectangle beside Lite. Allow Statu under System Settings → Privacy & Security → Accessibility and reopen the popover. Select an app to move its main window into halves, quarters or two-thirds, fill the usable screen, center, or resize by 10%.

Use the Desktop menu to send the selected app to another Mission Control desktop. All of that app’s windows move together, and windows it opens later follow until it quits. Create the desktops in Mission Control first; Statu cannot add them.

Save layout records one standard main window per eligible app in the selected mode, with its desktop number. Layouts saved by older versions have no desktop, so save them again. Full-screen and minimized windows are skipped. Positions are relative to each display’s usable area. Restore reapplies the layout without switching modes. Selecting a mode also restores its saved layout. Clear removes that mode’s layout. Apps may enforce minimum sizes or open windows late. Routine retries a missing ChatGPT window once when its saved layout is pending and the app has no windows. For other slow apps, retry Restore once they are ready.

## Dashboard & Telemetry

Click the menu bar indicator to open the native macOS 27 popover:

- **Health Verdict Banner:** Plain-language status headline with live context (e.g., *Quiet CPU · Normal memory · 56°C*, or the exact top culprit process when something needs attention).
- **CPU:** Total/User/System utilization, 1/5/15m load averages, live sparkline, plus click-to-inspect **Performance vs. Efficiency core bars** and **Top CPU processes**.
- **Memory:** macOS kernel **Memory Pressure** (`Normal` / `Elevated` / `Critical`), App / Wired / Compressed / Cached breakdown bar, Swap usage, and **Top Memory processes**.
- **GPU & Thermals:** Real-time GPU utilization (Renderer / Tiler / GPU memory via `IOAccelerator`), AppleSMC CPU & GPU die temperatures, Fan RPM (or *Fans silent*), `ProcessInfo.thermalState`, and total system wattage.
- **Storage:** APFS-aware available capacity (*important usage*), usage bar, and live Read/Write throughput (`IOBlockStorageDriver`).
- **Network & Battery:** Event-driven interface status (`NWPathMonitor`), local IP, live download/upload rates, plus battery charge, ETA, health %, cycle count, and temperature (automatically hidden on desktop Macs).
- **Power:** While plugged in, Input shows power entering the Mac and Charge shows power going into the battery (zero while full or on hold). Missing measurements appear as a dash. System consumption is shown separately under GPU & Heat.
- **Self-Footprint Readout:** Transparently displays Statu's own live CPU % and physical memory footprint in the footer.

## Engineered for Low Overhead

Measured on macOS 27.2.1 (Apple M1 Max, release build):

| Metric | Measured Value |
| :--- | :--- |
| Idle CPU (popover closed) | **0.0%** |
| Physical Memory (`MEM`) | **~11 MB** |
| App Bundle Size | **2.2 MB** |
| External Dependencies | **0** |

How it stays out of your way:

1. **Two-tier adaptive cadence:** Samples every **3.0s** with **500ms timer leeway** (allowing macOS to coalesce wakeups) when closed; switches to **1.5s** live mode only while the popover is open.
2. **On-demand process enumeration:** `libproc` never runs during healthy background ticks — only when inspecting the popover or diagnosing an active alert.
3. **Staggered slow metrics:** Storage capacity refreshes every 30s, battery every 15s, and cached single-call SMC keys every 6s in background.
4. **Event-driven & sleep-aware:** Pauses sampling completely on sleep (`NSWorkspace.willSleepNotification`), wakes cleanly, and reacts immediately to `ProcessInfo.thermalStateDidChangeNotification` and `NWPathMonitor`.
5. **Dirty-checked rendering:** Background ticks never invalidate SwiftUI views while closed, and `NSStatusBarButton` only redraws when the visible glyph or string actually changes.

## Health Evaluation Rules

Statu uses sustained-duration hysteresis so brief spikes don't flicker warnings:

- **Memory:** Evaluates `kern.memorystatus_vm_pressure_level` + swap pressure (ignores benign cached RAM).
- **Thermal:** Combines `ProcessInfo.thermalState` and AppleSMC die temperatures.
- **CPU / GPU:** Requires sustained high load (9–15s) before alerting, with lower recovery thresholds.
- **Storage:** Warns under 15 GB available; critical under 5 GB.
- **Battery:** Alerts at ≤15% / ≤7% only while discharging.

## Requirements

- **macOS 27.0** or later
- **Swift 6.4+** / **Xcode 27+**

## Build, Test & Install

```bash
# Run unit tests & live telemetry smoke test
swift test

# Package dist/Statu.app with the local Apple Development identity
./scripts/package-app.sh

# Install to /Applications and launch
ditto dist/Statu.app /Applications/Statu.app
open /Applications/Statu.app
```

Packaging selects the sole valid Apple Development identity. If several are installed, set `STATU_SIGNING_IDENTITY` to the certificate SHA-1 from `security find-identity -v -p codesigning`. Keep the same signing team and bundle identifier for updates. For a disposable build without a certificate, use `STATU_SIGNING_IDENTITY=- ./scripts/package-app.sh`. Ad-hoc builds can require renewed Accessibility approval after each change.

You can also open `Package.swift` directly in Xcode.

## Project Structure

```text
Sources/
├── StatuCore/
│   ├── Models.swift              # Snapshot, HealthReport, ProcessUsage, RingBuffer
│   ├── Formatting.swift          # Lightweight byte, rate, temperature, uptime formatters
│   ├── SMCReader.swift           # Cached-metadata AppleSMC sensor reader
│   ├── TelemetryCollectors.swift # Mach, BSD, IOKit & libproc collectors
│   ├── HealthEngine.swift        # Pure sustained-hysteresis health evaluator
│   └── SystemMonitor.swift       # Two-tier adaptive scheduler & MainActor store
└── Statu/
    ├── StatuApp.swift            # NSStatusItem, cached glyphs, NSPopover & context menu
    ├── Preferences.swift         # Menu bar mode, temperature unit, SMAppService login item
    ├── DashboardView.swift       # Native macOS 27 popover dashboard & inline settings
    └── Components.swift          # Canvas sparklines, P/E core bars, breakdown visuals
Tests/
└── StatuTests/
    └── StatuCoreTests.swift      # Unit tests + live macOS 27 telemetry smoke test
scripts/
└── package-app.sh                # Release build, CoreGraphics AppIcon.icns & app bundler
```

## License

MIT
