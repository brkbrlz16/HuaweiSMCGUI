# HuaweiSMCGUI

Settings and status for the HuaweiSMC kext on the Huawei MateBook 16
(Ryzen 7 5800H) Hackintosh, as a System Settings preference pane.

Needs the HuaweiSMC kext (0.4.2 or later). The pane only reads from the kext
and sends it requests; it has no driver of its own.

## Status: loading test 0.1

- **Status tab:** real values, read from the kext every 2 s while the pane is
  open: fans, CPU / memory / mainboard temperatures, battery power, charger and
  port, performance mode.
- **Battery, Controls, About tabs:** placeholders. The controls are not
  connected yet.
- The bottom of the Status tab shows whether System Settings may send a
  refresh request to the kext ("allowed" / "blocked").

## Build

Push to GitHub. The workflow builds on `macos-26-intel` and uploads
`HuaweiSMCGUI.zip` (containing `HuaweiSMC.prefPane`).

## Install

```
xattr -dr com.apple.quarantine HuaweiSMC.prefPane
mkdir -p ~/Library/PreferencePanes
cp -R HuaweiSMC.prefPane ~/Library/PreferencePanes/
```

Quit and reopen System Settings: third-party panes are listed at the bottom of
the sidebar.

Remove: `rm -rf ~/Library/PreferencePanes/HuaweiSMC.prefPane`
