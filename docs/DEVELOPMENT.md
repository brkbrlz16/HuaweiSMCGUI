# Development notes

## Building

GitHub Actions builds everything on `macos-26-intel` and uploads `HuaweiSMCGUI.zip` with the installer package. Xcode is
needed for the sidebar icon (`actool`). The steps are in `.github/workflows/build.yml`.

## Files

| Path | What |
|---|---|
| `Pane/` | the System Settings pane (SwiftUI in an `NSPreferencePane`) |
| `Helper/hwsmc.swift` | the background helper and the `hwsmc` command, in one program |
| `Helper/hwsmc-cpud.swift` | the CPU tuning service |
| `Shared/CPUTuning.swift` | profiles and limits, used by the pane and the service |
| `Installer/` | installer scripts and texts, the uninstaller and the check script |
| `Tools/make-icon.swift` | draws the icons at build time |

## Parts and permissions

| Part | Runs as | Why |
|---|---|---|
| Settings pane | you, sandboxed by System Settings | changes settings through the kext |
| HuaweiSMC Helper | you, started at login | indicators, hotkeys, Bluetooth, sound, notifications |
| `hwsmc-cpud` | root, started with macOS | the AMD kext only accepts changes from root |

The pane can't talk to the AMD kext itself. Its CPU Tuning requests go through the HuaweiSMC kext to `hwsmc-cpud`, which
checks every value before applying it.

## Undocumented macOS interfaces

- The glass of the indicators uses two private AppKit interfaces.
- Airplane mode uses undocumented IOBluetooth functions.

A macOS update could break either of them.

## Versions

The package version comes from `Pane/Info.plist`. For a new version, also change:

- `Helper/Info.plist`
- `Installer/distribution.xml`
- `HELPER_VERSION` in `Helper/hwsmc.swift`
- `PANE_VERSION` in `Pane/PaneModel.swift`
- `DAEMON_VERSION` in `Helper/hwsmc-cpud.swift`, only when the service changes
