# Performance Audit & Feature Proposals

This document summarizes the performance improvements implemented on `perf/improvements` and proposes concrete new features tailored to Statu's calm, zero-dependency, low-overhead macOS 27+ architecture.

---

## Performance Improvements Implemented

### 1. Cached-Service, Single-Property `GPUCollector`
- **Files:** `Sources/StatuCore/TelemetryCollectors.swift`, `Sources/StatuCore/SystemMonitor.swift`
- **Bottleneck:** `GPUCollector.sample()` ran on every tick (3.0s background / 1.5s live) and repeatedly queried the IOKit registry with `IOServiceGetMatchingServices("IOAccelerator")` followed by `IORegistryEntryCreateCFProperties`, serializing and bridging the entire `IOAccelerator` property tree just to read `"PerformanceStatistics"` and `"model"`.
- **Change:** Converted `GPUCollector` to a stateful collector that discovers `IOAccelerator` handles and static `"model"` names once, caches them (releasing handles cleanly in `deinit`), and reads *only* `"PerformanceStatistics"` via `IORegistryEntryCreateCFProperty` per tick. Automatically re-discovers once if a cached read fails (safe for dynamic GPU topology changes).
- **Measured Impact:** Benchmark on this Mac (200 iterations): **1,557.2 µs/op → 25.5 µs/op** (**61.2× faster / 98.4% reduction** in per-tick GPU sampling latency).

### 2. Scope-Aware Menu Bar Change Filtering
- **Files:** `Sources/StatuCore/SystemMonitor.swift`, `Sources/Statu/StatuApp.swift`
- **Bottleneck:** `TelemetryWorker.emit()` always hashed `cpuPct`, `memPct`, and `netBucket` into `MenuSignature` regardless of `MenuBarMode`. In default **Adaptive** and **Minimal** modes when healthy and the popover is closed, every ±1% CPU fluctuation spawned a `Task { @MainActor }` and woke the main thread/AppKit only for `renderMenuBar` to exit as a no-op.
- **Change:** Added `MenuBarUpdateScope` (`.healthOnly`, `.vitals`, `.full`) and `SystemMonitor.setMenuBarUpdateScope(_:)`, synced by `AppDelegate` from `preferences.menuBarMode`. `TelemetryWorker.emit()` now compares only fields visible in the active mode, and immediately emits fresh state when the scope changes.
- **Concrete Impact:** Eliminates unnecessary background `Task { @MainActor }` allocations and main-thread wakeups during idle healthy monitoring in **Adaptive** and **Minimal** modes (~0 background MainActor wakeups/min while healthy vs. ~15–20/min previously), and avoids network-driven wakeups in **Vitals** mode.

### 3. Zero-Sort Top-K `ProcessCollector` with Reusable Buffers & Lazy UTF-8 Name Resolution
- **Files:** `Sources/StatuCore/TelemetryCollectors.swift`
- **Bottleneck:** `ProcessCollector.sample(limit: 5)` allocated a fresh `[pid_t]` array, a fresh `nextCPUTimeNS` dictionary, and a `results` array for every qualifying process (`≥ 32 MB` RSS or `≥ 0.5%` CPU), resolved `proc_pidpath` + `NSString.lastPathComponent` for all qualifying processes up front, and ran `.filter` + two full `.sorted` passes.
- **Change:**
  - Reuses `pidBuffer`, `pathBuffer`, and double-buffered CPU-time dictionaries (`swap` + `removeAll(keepingCapacity: true)`).
  - Maintains two bounded top-K lists (`limit = 5`) during the single PID scan with O(1) fast-path rejection, eliminating the intermediate `results` array, `.filter`, and full `.sorted` passes.
  - Defers `cachedProcessName(for:)` until after the scan (resolving at most `2 × limit` winning PIDs) and extracts the basename directly from UTF-8 bytes without `NSString` bridging.
- **Measured Impact:** On this Mac, cold-scan `proc_pidpath` lookups drop from **25+ qualifying processes** (80–150+ on busier workstations) to **≤ 10 winning PIDs** (~60–90% fewer name-resolution syscalls), with zero intermediate `ProcessUsage` array allocations or full sorts on every live tick.

### 4. Low-Allocation `NetworkCollector` & Single-Allocation `RingBuffer.values`
- **Files:** `Sources/StatuCore/TelemetryCollectors.swift`, `Sources/StatuCore/Models.swift`
- **Bottleneck:** `NetworkCollector.sample()` allocated a Swift `String(cString:)` for every `ifaddrs` entry (~40–80 entries per tick) before filtering down/loopback/virtual interfaces, and allocated a 1025-byte `[CChar]` (`NI_MAXHOST`) + `[UInt8]` array for `getnameinfo` on every active IPv4 address. Meanwhile, `RingBuffer.values` allocated 3 arrays (`Array(slice1) + Array(slice2)`) on every read (5× per live tick).
- **Change:**
  - `NetworkCollector` now filters `IFF_UP`/`IFF_RUNNING`/`!IFF_LOOPBACK` and physical prefixes (`en*`, `pdp_ip*`) directly on raw C `ifa_name` bytes, and formats IPv4 addresses with `inet_ntop(AF_INET, ...)` into a 16-byte stack-allocated `withUnsafeTemporaryAllocation` buffer.
  - `RingBuffer.values` preallocates a single `[Element]` with `reserveCapacity(capacity)` and appends both slices in-place.
- **Concrete Impact:** Eliminates ~40–80 `String` allocations and 1025-byte heap buffers per tick in `NetworkCollector` (~4% faster wall-clock time, dominated by the `getifaddrs` syscall itself) and reduces `RingBuffer.values` array allocations by **67%** (3 → 1 per history buffer).

---

## Verification

- `swift test` — **12/12 tests passed** (including new unit tests for `RingBuffer` exact-capacity wrap-around, `ProcessCollector` top-K ordering, cached `GPUCollector` repeated reads, and `NetworkCollector` sampling).
- `swift build -c release` — **clean production build** with zero warnings or errors under Swift 6 strict concurrency.

---

## Concrete Feature Proposals for Statu

### 1. Session Incident Timeline ("What Just Happened?")
- **Problem:** When a Mac stutters during a full-screen call or build and recovers before the user opens the popover, `HealthEngine`'s diagnosis is gone.
- **Proposal:** Store the last 20 health escalations in a fixed-capacity `RingBuffer<HealthIncident>` inside `TelemetryWorker` (recording start/end timestamps, domain, peak level, headline, and top culprit process). Display a subtle "Recent" badge in the popover header when incidents occurred this session so users can review past spikes in one click.
- **Overhead:** ~2 KB RAM, zero background I/O, zero extra syscalls.

### 2. Opt-In Critical Alerts via Native Notifications (`UNUserNotificationCenter`)
- **Problem:** In full-screen apps (Xcode, games, presentations), the menu bar is hidden, so critical states (thermal throttling, critical memory pressure, `< 5 GB` disk, `≤ 7%` battery) go unseen.
- **Proposal:** Add an opt-in "Notify on Critical Alerts" toggle in Settings that posts a native macOS notification *only* on transitions into `.critical` (reusing `HealthEngine`'s sustained hysteresis) with a per-domain cooldown (e.g., 15 minutes) to prevent notification fatigue.
- **Overhead:** Event-driven on state transitions only; 0% idle cost.

### 3. One-Click Process Actions in CPU & Memory Inspectors
- **Problem:** Statu surfaces the exact culprit process in `ProcessRow`, but acting on a runaway process still requires opening Activity Monitor and searching for it.
- **Proposal:** Add lightweight hover/context actions on `ProcessRow`: **Reveal in Finder** (reusing `proc_pidpath`), **Copy Process Info** (name, PID, CPU%, RAM), and **Quit / Force Quit** for user-owned apps via `NSRunningApplication(processIdentifier:)` with confirmation.
- **Overhead:** UI-only when the inspector drawer is open; zero background cost.

### 4. Health Sensitivity Profiles & Per-Domain Mute (`HealthEngine.Config`)
- **Problem:** `HealthEngine.Config` already cleanly parameterizes every threshold, but users cannot adjust them for different workflows (e.g., local LLM / Xcode compilation tolerating high CPU/GPU vs. battery-first travel mode).
- **Proposal:** Expose 3 presets in Settings — **Balanced** (current defaults), **Heavy Workload** (higher CPU/GPU/thermal tolerance), and **Battery Saver** (earlier thermal/battery warnings) — plus optional per-domain muting, persisted in `Preferences` and applied directly to `HealthEngine.Config`.
- **Overhead:** Zero runtime overhead; pure config values passed to the existing evaluator.

### 5. One-Click Diagnostics Copy & Headless `--status` / `--json` CLI Mode
- **Problem:** `StatuCore` is already cleanly separated from the AppKit/SwiftUI UI, yet developers and power users can't easily paste a structured health summary into bug reports or query Statu from scripts/statuslines.
- **Proposal:** Add a **Copy Health Snapshot** action in the popover/context menu (copying a concise Markdown summary of health, vitals, thermals, and top culprits to `NSPasteboard`) and a lightweight `--status` / `--json` flag that runs a single 250ms sample via `StatuCore` and exits cleanly without starting `NSApplication`.
- **Overhead:** On-demand only; zero impact on the resident menu bar app.
