# HuaweiSMCGUI

The macOS side of the **[HuaweiSMC](https://github.com/brkbrlz16/HuaweiSMC)**
kext for the **Huawei MateBook 16 (AMD Ryzen 7 5800H)** Hackintosh. It has a
System Settings pane, a background helper, a CPU tuning service and the
`hwsmc` command, installed together by **HuaweiSMC.pkg**.

> Not affiliated with or endorsed by Huawei, Apple, AMD or RyzenStatus.

## Features

**System Settings → HuaweiSMC** (bottom of the sidebar; the Huawei key opens it)

- **Power**: power source, charger wattage and port, power use, performance
  mode, firmware power limits, CPU Tuning
- **Charging**: macOS battery management status, custom charge limit,
  Charge to Full Once, charging sound
- **Battery Health**: maximum capacity and cycle count; ⓘ shows capacities,
  cell voltages, temperature, manufacture date and serial
- **Temperatures and Fans**
- **Keyboard**: backlight level, backlight timeout, Fn key priority (shared
  with Huawei PC Manager in Windows), on-screen indicators on/off
- **About**: helper status, versions, Uninstall
- A ? button that opens this page

**CPU Tuning** (Power → CPU Tuning → Options…)

- Energy Profile (EPP): Performance, Balanced Perf, Balanced Power, Power Save
- Power presets with this laptop's values: Eco, Balance, Performance,
  Extreme, plus *Recommended for this laptop*
- Custom profiles: deep idle (CC6), boost (CPB), package power limit (PPT),
  cHTC temperature limit, maximum boost clock, EPP and an idle clock limit.
  Customize… on a preset makes an editable copy. Import and export (the file
  format is the same as RyzenStatus'). Settings this processor can't use say
  so (the Ryzen 7 5800H's firmware has no cHTC or boost clock limit).
- Idle clock limit: RyzenStatus' own mechanism. The load is read every 1.5 s
  (the GPU every 10 s) and each reading is idle, in between or busy; the
  limit applies once the readings settle at idle and lifts at the first
  busier one. "Idle below" and "Busy above" thresholds, and a switch that
  turns every profile's limit off.
- After every apply, each value is read back from the CPU and the power
  limit is checked in the firmware's own table; anything different shows in
  orange and goes into `/Library/Logs/hwsmc-cpud.log`.
  While the AMD kext's heat guard holds EPP at Power Save (over 95 °C until
  under 85 °C, usual right after a cold start), the pane says so in grey and
  checks again every 30 seconds until your EPP is back.
- After sleep, Huawei's firmware holds the fast and slow power limits at 80%
  of what's asked until the next restart. HuaweiSMC notices it in the
  firmware's table and asks for more, so fast and slow land on the profile's
  limit; the Now section shows when this is happening.
- A fresh install starts with *Recommended for this laptop* and the idle
  clock limit on (idle below 8%, busy above 85%), as soon as the AMD kexts are
  present.
- `hwsmc cpu` (once) or `hwsmc cpu --watch` (every second) in Terminal:
  package power and temperature, the firmware's STAPM, slow and fast limits
  with their current values, battery draw, core clocks, load, EPP, boost,
  CC6, the clock cap and the profile in force. It reads only while it runs.
- Applied again after every wake, and after the charger is connected or
  removed (Huawei's firmware loads its own limits then). Held while macOS Low
  Power Mode is on (with AMDRyzenLPMEnabler loaded), set aside while Huawei's
  performance mode is on.
- Needs DrogaBox's **AMDRyzenCPUPowerManagement** and **SMCAMDProcessor**
  kexts, 3.46.0 or later, installed together from the same
  [release](https://github.com/DrogaBox/ryzenstatus-utils/releases). Without
  them the button stays greyed out.
- Quit RyzenStatus while using it, so the two don't change the same settings.
  Once it works, the `-amdpnopchk` boot argument is no longer needed.

**HuaweiSMC helper** (runs in the background for every user)

- On-screen indicators in the macOS 26 style (Liquid Glass, top right) for
  keyboard brightness (F3), microphone mute (F7), airplane mode (F9) and
  performance mode (Fn+P)
- Mic mute with the key's LED following the mute state; airplane mode turns
  Wi-Fi and Bluetooth off and restores them
- The Huawei key (F10) opens the settings pane
- The Mac charging sound when you connect power (no polling: it reacts to
  macOS's power-source notifications)
- Notifications for Charging On Hold (with *Charge to Full Now*), full
  charges, slow or unsupported chargers. With the indicators off, also mic,
  airplane and performance mode.
- Keeps the custom charge limit applied after login

## Requirements

- HuaweiSMC kext 0.5.1 or later in your OpenCore EFI (installed separately)
- For CPU Tuning: AMDRyzenCPUPowerManagement and SMCAMDProcessor 3.46.0 or
  later ([DrogaBox/ryzenstatus-utils](https://github.com/DrogaBox/ryzenstatus-utils/releases))
- macOS 26 (Tahoe)
- Recommended: [brkbrlz16/VirtualSMC](https://github.com/brkbrlz16/VirtualSMC)
  for the macOS charge limit status

## Install and uninstall

Open **HuaweiSMC.pkg** (from Releases or the latest Actions build) and follow
the installer. It installs the pane for all users, starts the helper and adds
`hwsmc` to `/usr/local/bin`. The first time you press F9, allow HuaweiSMC to
use Bluetooth.

To uninstall, use **Uninstall…** in the pane's About section, or run
`sudo "/Library/Application Support/HuaweiSMC/uninstall.sh" --limit-off`.
Both also turn the custom charge limit off. The kext stays in your EFI.

## `hwsmc` commands

| Command | |
|---|---|
| `hwsmc status` | everything the kext reports |
| `hwsmc settings` | open the pane |
| `hwsmc log` | how the last session ended, what woke the laptop the last 8 times, and the EC's own log of shutdowns and wakes (kext 0.7.0 or later) |
| `hwsmc chargelimit off\|50..100` | custom charge limit |
| `hwsmc chargefull [cancel]` | charge to 100% once |
| `hwsmc perf on\|off\|status` | performance mode (on AC, 20% battery or more) |
| `hwsmc fnpriority functions\|hotkeys\|status` | Fn key priority |
| `hwsmc kbdtimeout 0\|5\|10\|15\|30\|60\|300` | backlight timeout, seconds |
| `hwsmc hud on\|off\|status` | on-screen indicators |
| `hwsmc kbdhud test` | show each indicator once |
| `hwsmc chime on\|off\|status\|test` | charging sound |
| `hwsmc kbdhud dim dark\|light 0..0.6`, `variant N\|off\|default`, `clear\|regular` | tune the indicator glass |
| `hwsmc mic`, `hwsmc airplane` | same as F7, F9 |
| `hwsmc ecdump` | read-only dump of the EC |
| `hwsmc version` | helper version |
| `hwsmc check` | guided check of the kext, helper and pane (saves a report to the Desktop) |

## Notes

- The pane is sandboxed by System Settings, so it changes settings through the
  kext; the helper does what needs more access (Bluetooth, uninstalling).
- The AMD kext only accepts changes from root, so CPU Tuning goes through a
  small root process, `hwsmc-cpud` (a LaunchDaemon). It only acts on requests,
  wakes, and Low Power Mode or performance mode changes; the idle clock limit
  checks the load every 1.5 s, and only while the profile in force uses it.
  Its log is `/Library/Logs/hwsmc-cpud.log`.
- The indicators use two undocumented AppKit interfaces for their glass. If a
  macOS update breaks the look, `hwsmc kbdhud variant off` switches to the
  standard glass.
- Airplane mode uses undocumented IOBluetooth functions.

## Build

GitHub Actions builds the helper, CPU tuning service, pane, icon and installer package on
`macos-26-intel` and uploads `HuaweiSMCGUI.zip`.

## License and credits

BSD 3-Clause, see [LICENSE](LICENSE). Credits and references are in
[CREDITS.md](CREDITS.md).
