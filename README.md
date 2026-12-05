# HuaweiSMCGUI

The macOS side of the HuaweiSMC kext for the Huawei MateBook 16
(Ryzen 7 5800H) Hackintosh: a **System Settings pane**, the **HuaweiSMC helper**
and the `hwsmc` command, installed together by **HuaweiSMC.pkg**.

Needs the HuaweiSMC kext **0.4.3 or later** in your OpenCore EFI (installed
separately). The pane and helper only talk to the kext; they have no drivers.

## What's in it

**System Settings → HuaweiSMC** (bottom of the sidebar; the Huawei key opens it too)

| Section | |
|---|---|
| Power | battery and charging state, charger wattage and port, power use on battery, performance mode, the firmware's processor power limits |
| Charging | macOS battery management status (through the VirtualSMC fork), optional custom charge limit with confirmation |
| Battery Health | maximum capacity, cycle count; ⓘ opens capacity, cells, voltage, temperature, name, manufacturer, serial, manufacture date |
| Temperatures and Fans | processor, memory, mainboard, battery, both fans |
| Keyboard | backlight timeout, Fn key priority (shared with Windows) |
| About | helper status, versions |

Built with SwiftUI's grouped form, the layout System Settings uses for its own
pages. Temperatures follow your region's unit.

**HuaweiSMC helper** (`HuaweiSMC Helper.app`, runs in the background for every user)

- F7 mute the microphone (LED follows the mute state), F9 airplane mode,
  Huawei key (F10) opens the settings pane
- notifications for slow / unsupported chargers and performance mode, as a
  normal Mac app: listed under **HuaweiSMC** in System Settings → Notifications,
  with this Mac's MacBook Pro icon and an SF Symbol for each event; clicking one
  opens the settings
- keeps a copy of the custom charge limit as a fallback (see below)

**`hwsmc`** in Terminal: `hwsmc status`, `hwsmc settings`, `hwsmc chargelimit`,
`hwsmc perf`, `hwsmc fnpriority`, `hwsmc kbdtimeout`, `hwsmc ecdump`, …

## Custom charge limit

Off by default: macOS manages charging through the VirtualSMC fork. Turning it
on asks for confirmation (and says if macOS is currently holding the charge),
because while it's on, HuaweiSMC enforces its limit and macOS's battery
management can't change it.

The kext stores the limit in NVRAM and applies it from boot, before login, so
it survives sleep and restarts. If the firmware / OpenCore doesn't keep NVRAM,
the pane says so, and the helper applies its own copy at each login instead.

## Install

1. Download `HuaweiSMCGUI.zip` from the latest Actions run and unzip it.
2. Open `HuaweiSMC.pkg`. It isn't signed by an Apple developer ID, so macOS
   will refuse it the first time: open **System Settings → Privacy & Security**,
   scroll down and click **Open Anyway**. Or install from Terminal:
   `sudo installer -pkg HuaweiSMC.pkg -target /`
3. Allow notifications when macOS asks.

The installer replaces older manual installs (the per-user LaunchAgent,
`/usr/local/bin/hwsmc`, test panes).

Installs to:

```
/Library/PreferencePanes/HuaweiSMC.prefPane
/Library/Application Support/HuaweiSMC/HuaweiSMC Helper.app
/Library/Application Support/HuaweiSMC/uninstall.sh
/Library/LaunchAgents/com.local.hwsmc.plist
/usr/local/bin/hwsmc  (link to the helper)
```

Helper log: `~/Library/Logs/hwsmc.log`

## Uninstall

```
sudo "/Library/Application Support/HuaweiSMC/uninstall.sh"
```

## Build

Push to GitHub. The workflow runs on `macos-26-intel`: it renders the icon
from Apple's SF Symbols, builds the helper app and the pane with `swiftc`,
signs them ad hoc and packs `HuaweiSMC.pkg` with `pkgbuild` / `productbuild`.
