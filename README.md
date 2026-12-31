# HuaweiSMCGUI

The **HuaweiSMC** settings pane, on-screen indicators and CPU tuning for
**[HuaweiSMC](https://github.com/brkbrlz16/HuaweiSMC)**, the kext that makes the Huawei MateBook 16 (Ryzen 7 5800H) behave
more like a real MacBook.

![The HuaweiSMC pane in System Settings](docs/screenshot.png)

## How it fits together

This is the part you see. The work on the hardware is done by kexts in your OpenCore EFI:

| Project | What it brings | Needed? |
|---|---|---|
| **[HuaweiSMC](https://github.com/brkbrlz16/HuaweiSMC)** | hotkeys, power button, sensors, custom charge limit, waking from sleep | yes, 0.7.3 or later recommended |
| **HuaweiSMCGUI** (this package) | the settings pane, on-screen indicators, charging sound, notifications and CPU Tuning | |
| **[VirtualSMC fork](https://github.com/brkbrlz16/VirtualSMC)** | macOS's own charge limit, charger wattage, battery temperature and cell voltages. The pane shows its status under Charging. | recommended |
| **[DrogaBox's AMD kexts](https://github.com/DrogaBox/ryzenstatus-utils/releases)** | access to the processor's settings | only for CPU Tuning |

There are two charge limits: macOS's own, which works through the VirtualSMC fork, and the custom one in this pane. While
the custom one is on, it overrides macOS's.

## The settings pane

You'll find **HuaweiSMC** at the bottom of the System Settings sidebar, or press the Huawei key. There you can:

- **Power:** see the battery, the charger's wattage and port, the power use and the processor's power limits, and turn on
  performance mode.
- **CPU Tuning:** choose how the processor balances speed, heat and battery life.
- **Charging:** see what macOS's own charge limit is doing, set a custom limit, charge to full once, and turn the charging
  sound on or off.
- **Battery Health:** see the maximum capacity and cycle count. The ⓘ button adds capacities, cell voltages, temperature,
  manufacture date and serial number.
- **Temperatures and Fans:** the processor, memory, mainboard and battery, and both fans.
- **Keyboard:** see the backlight level, and set its timeout, the Fn key priority and the on-screen indicators.
- **About:** see the versions, check the helper, and uninstall everything except the kext.

System Settings' search finds the pane by words such as "charge limit" or "fan".

## In the background

- **On-screen indicators** in the macOS 26 style for keyboard brightness, microphone mute, airplane mode and performance
  mode.
- **Hotkeys:** F7 mutes the microphone and its light follows, F9 turns Wi-Fi and Bluetooth off and back on, and the Huawei
  key opens the pane.
- **The Mac charging sound** when you connect the charger.
- **Notifications** when charging is on hold, with a **Charge to Full Now** button, when the battery is full, and when a
  charger is slow or doesn't supply power.
- **The `hwsmc` command** shows and changes the same things in Terminal, and tells you
  [what woke the laptop](docs/COMMANDS.md).

## CPU Tuning

Under **Power > CPU Tuning > Options...** you can pick a preset (Eco, Balance, Performance, Extreme or *Recommended for this
laptop*) or make your own profile, import and export profiles, and lower the clock while the laptop is idle. A new install
starts with the recommended one.

It needs **AMDRyzenCPUPowerManagement** and **SMCAMDProcessor** 3.46.0 or later, both from the same
[DrogaBox release](https://github.com/DrogaBox/ryzenstatus-utils/releases). Without them, the button stays gray and
everything else still works.

Quit RyzenStatus while you use it, so that the two don't change the same settings.
[More about CPU Tuning](docs/CPU-TUNING.md).

## Install

1. Install the [HuaweiSMC kext](https://github.com/brkbrlz16/HuaweiSMC#install) first, and read its warning.
2. Under **Actions**, open the latest successful run and download `HuaweiSMCGUI` (you need to be signed in to GitHub).
3. Unzip it until you see `HuaweiSMC.pkg`, and open that. It isn't signed, so macOS blocks it at first: go to **System
   Settings > Privacy & Security** and click **Open Anyway**.
4. Quit and reopen System Settings, then open **HuaweiSMC**.
5. The first time you press F9, allow HuaweiSMC to use Bluetooth.

You need macOS 26 (Tahoe). To upgrade, install the new package over the old one. Your settings are kept.

## If something doesn't work

```sh
hwsmc check     # guided check, saves a report to the Desktop
hwsmc status    # everything the kext reports
hwsmc log       # what woke the laptop, and how the last session ended
```

If the pane says that the kext isn't loaded, check the kext's
[install steps](https://github.com/brkbrlz16/HuaweiSMC#install). All commands are in [docs/COMMANDS.md](docs/COMMANDS.md).

When you open an issue, please include the report from `hwsmc check` and your macOS version. Remove your battery's serial
number if it's in there and you don't want to share it.

## Uninstall

Click **Uninstall...** at the bottom of the pane, or run:

```sh
sudo "/Library/Application Support/HuaweiSMC/uninstall.sh" --limit-off
```

Both also turn off your custom charge limit. The kext stays in your EFI, and CPU settings stay as they are until the next
restart.

## More

| | |
|---|---|
| [docs/CPU-TUNING.md](docs/CPU-TUNING.md) | Every CPU Tuning setting, and how it behaves |
| [docs/COMMANDS.md](docs/COMMANDS.md) | All `hwsmc` commands |
| [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) | How the project is laid out and built |
| [CHANGELOG.md](CHANGELOG.md) | What changed in each version |
| [CREDITS.md](CREDITS.md) | Credits and references |

## Related projects

For the same laptop:

- **[HackintoshFP](https://github.com/brkbrlz16/HackintoshFP)** and **[HackintoshFPGUI](https://github.com/brkbrlz16/HackintoshFPGUI)**: the fingerprint sensor, with a
  settings pane in the same style.

For AMD Ryzen and other Hackintoshes:

- **[AMDRyzenLPMEnabler](https://github.com/brkbrlz16/AMDRyzenLPMEnabler)**: makes macOS Low Power Mode work on AMD. CPU Tuning steps aside while
  Low Power Mode is on.
- **[AMDRyzenWatchdog](https://github.com/brkbrlz16/AMDRyzenWatchdog)**: shows why the machine last reset, and can restart it when macOS is
  completely frozen.
- **[RyzenXHCIBootFix](https://github.com/brkbrlz16/RyzenXHCIBootFix)**: fixes random freezes while macOS starts.
- **[IntelBTWakeFix](https://github.com/brkbrlz16/IntelBTWakeFix)**: brings Intel Bluetooth back quickly after sleep.
- **[IntelBTIdle](https://github.com/brkbrlz16/IntelBTIdle)**: lets Intel Bluetooth suspend while it's idle.
- **[HackintoshWakeKeyPressFix](https://github.com/brkbrlz16/HackintoshWakeKeyPressFix)** (WakeUpScr): the earlier workaround for a screen that
  stays dark after a wake. HuaweiSMC 0.7.0 and later do this themselves, so you don't need it on this laptop. It's still
  useful on other Hackintoshes.

## Credits and license

Made by **brkbrlz16**, who had the idea, made the design decisions and did all the testing. **Claude** (Anthropic) wrote much
of the code and documentation. It's tested on one laptop, so review it before you rely on it.

CPU Tuning uses the kexts from **[DrogaBox](https://github.com/DrogaBox/ryzenstatus-utils)** and follows RyzenStatus.
Everything else is in [CREDITS.md](CREDITS.md).

BSD 3-Clause, see [LICENSE](LICENSE). Not affiliated with or endorsed by Huawei, Apple, AMD or RyzenStatus.
