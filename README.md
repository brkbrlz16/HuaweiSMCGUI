# HuaweiSMCGUI

The macOS side of the **[HuaweiSMC](https://github.com/brkbrlz16/HuaweiSMC)**
kext for the **Huawei MateBook 16 (AMD Ryzen 7 5800H)** Hackintosh. It has a
System Settings pane, a background helper and the `hwsmc` command, installed
together by **HuaweiSMC.pkg**.

> Not affiliated with or endorsed by Huawei or Apple.
<img width="996" height="1003" alt="Screenshot 2026-12-13 at 14 40 14" src="https://github.com/user-attachments/assets/5c090226-d8fd-4c85-8d87-3667ffb025b2" />

## Features

**System Settings → HuaweiSMC** (bottom of the sidebar; the Huawei key opens it)

- **Power**: power source, charger wattage and port, power use, performance
  mode, firmware power limits
- **Charging**: macOS battery management status, custom charge limit,
  Charge to Full Once, charging sound
- **Battery Health**: maximum capacity and cycle count; ⓘ shows capacities,
  cell voltages, temperature, manufacture date and serial
- **Temperatures and Fans**
- **Keyboard**: backlight level, backlight timeout, Fn key priority (shared
  with Huawei PC Manager in Windows), on-screen indicators on/off
- **About**: helper status, versions, Uninstall
- A ? button that opens this page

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

- HuaweiSMC kext 0.4.10 or later in your OpenCore EFI (installed separately)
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
- The indicators use two undocumented AppKit interfaces for their glass. If a
  macOS update breaks the look, `hwsmc kbdhud variant off` switches to the
  standard glass.
- Airplane mode uses undocumented IOBluetooth functions.

## Build

GitHub Actions builds the helper, pane, icon and installer package on
`macos-26-intel` and uploads `HuaweiSMCGUI.zip`.

## License and credits

BSD 3-Clause, see [LICENSE](LICENSE). Credits and references are in
[CREDITS.md](CREDITS.md).
