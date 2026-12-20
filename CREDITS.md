# Credits

HuaweiSMCGUI is written by **brkbrlz16** and released under the BSD 3-Clause
License (see [LICENSE](LICENSE)). It contains no third-party code. It builds
on, works with, or learned from, the work below. None of these people or projects endorse
HuaweiSMCGUI.

## Apple

- **macOS frameworks**: AppKit, SwiftUI, PreferencePanes, IOKit, CoreAudio,
  CoreWLAN, UserNotifications. Apple's Installer tools build the package.
- **SF Symbols**: used for the controls, notifications and on-screen indicators,
  under Apple's terms for SF Symbols. They are not used in any app icon: the
  HuaweiSMC icon is an original drawing (`Tools/make-icon.swift`). The keyboard
  "off" indicator icon is drawn from the `light.max` symbol, struck through.
- **Charging sound**: macOS's own PowerChime sound, played from where macOS
  keeps it. It is not included in this project.
- **Human Interface Guidelines** (Materials): the recipe for clear Liquid Glass
  with a dimming layer behind it, used for the on-screen indicators.
- **Private interfaces**: the helper uses a few undocumented macOS functions:
  - `IOBluetoothPreferenceGetControllerPowerState` and
    `IOBluetoothPreferenceSetControllerPowerState`, for airplane mode
  - AppKit's `_setForceMainAppearance:` and the glass view's `set_variant:`,
    for the on-screen indicators' glass

  They may change in future macOS versions.

## References (knowledge, no code copied)

- **[StarBar](https://github.com/rossshannon/StarBar)** by rossshannon, pull
  request #9: why Liquid Glass shows no refraction when its window ends at the
  glass, and how the regular and clear styles compare.
- **[mygo](https://github.com/egoist/mygo)**, issue #598: clear Liquid Glass
  frosts in inactive windows, and `_setForceMainAppearance:` keeps a window
  drawn as active.
- **[MonitorControl](https://github.com/MonitorControl/MonitorControl)**: its
  notes on the macOS 26 brightness and volume indicators showed that a custom
  indicator was needed.
- **[YogaSMC](https://github.com/zhen-zen/YogaSMC)** by zhen-zen: the idea of a
  settings app for a laptop's vendor kext, with a charge-limit slider.

## CPU Tuning

- **[AMDRyzenCPUPowerManagement and SMCAMDProcessor](https://github.com/DrogaBox/ryzenstatus-utils)**
  by DrogaBox, based on trulyspinach's SMCAMDProcessor (BSD 3-Clause). CPU
  Tuning talks to these kexts through their user-client interface (the
  selectors documented in their source). They are not included here: install
  them from DrogaBox's releases.
- **[RyzenStatus](https://github.com/DrogaBox/ryzenstatus-utils)** by DrogaBox
  (GPL-3.0): the model for the CPU Tuning sheet: which levers to offer, the
  order they are applied in, how the idle clock limit decides the CPU is idle,
  and the profile file format, which HuaweiSMC reads and writes so profiles
  move between the two. No RyzenStatus code is used; HuaweiSMCGUI's
  implementation is its own. RyzenStatus is a trademark of its maintainer.
- **ZenTune**: the power-limit values of the Eco, Balance, Performance and
  Extreme presets for H-series mobile APUs, as RyzenStatus also uses them.

## Related projects

- **[HuaweiSMC](https://github.com/brkbrlz16/HuaweiSMC)**: the kext this pane
  and helper control.
- **[brkbrlz16/VirtualSMC](https://github.com/brkbrlz16/VirtualSMC)**: the
  author's VirtualSMC fork. Its SMCBatteryManager supplies the macOS charge
  limit status shown in the pane.

## Development

Developed by brkbrlz16, with **Claude** (Anthropic) as AI contributor for
code, design and documentation. All testing on real hardware by brkbrlz16.

## Trademarks

Huawei and MateBook are trademarks of Huawei Technologies Co., Ltd. Apple, Mac,
macOS and SF Symbols are trademarks of Apple Inc. AMD and Ryzen are
trademarks of Advanced Micro Devices, Inc. This project is not affiliated with
or endorsed by Huawei, Apple, AMD, DrogaBox or RyzenStatus.
