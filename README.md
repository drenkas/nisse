<div align="center">
  <img src="assets/icon.svg" width="84" height="84" alt="Nisse icon">
  <h1>Nisse</h1>
  <p><strong>Native, ultra-lightweight macOS menu bar system monitor for Apple Silicon.</strong></p>
  <p>Built with Swift 6, AppKit, SwiftUI, and direct IOKit / AppleSMC telemetry.</p>
</div>

---

## Features

- **Menu Bar Live Metrics** — Displays `CPU %`, `CPU Temp °C`, and `RAM %` directly in the macOS menu bar as a native template image that redraws only when formatted values change.
- **Native Dark Translucent Popover** — Built on `NSPopover` + `NSVisualEffectView` with 6 live telemetry cards:
  - **CPU**: total load, per-core utilization bars, and die temperature (AppleSMC with IOHID fallback).
  - **GPU**: utilization, temperature, power draw, and rolling history sparkline.
  - **Memory**: Activity Monitor–aligned usage formula, breakdown, and macOS memory pressure state.
  - **Disk**: APFS available capacity alongside live Read / Write throughput (`MB/s`).
  - **Network**: 64-bit interface RX / TX throughput counters with a dual sparkline.
  - **Fan**: live RPM, speed percentage, and instant mode switching (`Auto` / `Cool 70%` / `Max 100%`).
- **Grouped Top Processes** — Groups `.app` bundles by application and UID (summing helper and renderer processes), refreshes every 4s with automatic hover-pause, and provides quick `Copy PID`, `Terminate`, and `Force Kill` actions.
- **Two-Tier Polling Architecture** — Designed for ~`0%` idle CPU overhead: background sampling only polls lightweight menu bar metrics, and the popover's SwiftUI view hierarchy is created on open and torn down on close.

## Requirements

- **macOS 14.0+** (Apple Silicon recommended)
- **Swift 6.0+** / **Xcode**

## Build & Run

Build and package the ad-hoc signed `.app` bundle:

```bash
./scripts/build_app.sh
```

Launch the app:

```bash
open dist/Nisse.app
```

Run the test suite:

```bash
swift test
```

## Passwordless Fan Control

Reading fan RPM works without elevated privileges, while switching fan modes (`Auto`, `Cool 70%`, `Max 100%`) requires root access to write AppleSMC keys.

The first time you change the fan mode, Nisse prompts once for administrator authentication to:

1. Copy the bundled helper binary to `/Library/PrivilegedHelperTools/com.nisse.fan-helper` (`root:wheel`, `0755`, verified by SHA-256 digest against the bundled binary before execution).
2. Create a tightly scoped sudoers rule at `/private/etc/sudoers.d/nisse-fan-helper` (`0440`), validated with `visudo -cf` before installation, allowing your user passwordless execution of only the three literal commands (`auto`, `cool`, `max`).

To revoke and uninstall the privileged fan helper at any time:

```bash
sudo rm -f /Library/PrivilegedHelperTools/com.nisse.fan-helper /private/etc/sudoers.d/nisse-fan-helper
```

## Project Structure

```text
nisse/
├── Sources/
│   ├── NisseCore/        # Telemetry providers (CPU, GPU, Memory, Disk, Network, Fan, Processes), SMC/HID readers & MetricsStore
│   ├── NisseApp/         # Menu bar status item renderer, NSPopover controller & SwiftUI telemetry cards
│   └── NisseFanHelper/   # Privileged CLI helper for applying AppleSMC fan modes
├── Tests/
│   └── NisseCoreTests/   # Unit tests for telemetry math, grouping, ring buffers & fan helper safety checks
└── scripts/
    └── build_app.sh      # Release build, .app bundle packaging, icon generation & ad-hoc codesigning
```
