# `hwsmc` commands

The package installs `hwsmc` in `/usr/local/bin`.

## Information

| Command | What it does |
|---|---|
| `hwsmc status` | shows everything the kext reports |
| `hwsmc log` | shows how the last session ended, the last 8 wakes, and the laptop's own log (kext 0.7.0 or later) |
| `hwsmc cpu [--watch]` | shows processor power, limits, clocks and the CPU Tuning profile |
| `hwsmc check` | runs a guided check and saves a report to the Desktop |
| `hwsmc ecdump` | shows the embedded controller's registers |
| `hwsmc version` | shows the helper's version |

## Settings

| Command | What it does |
|---|---|
| `hwsmc settings` | opens the pane |
| `hwsmc chargelimit off\|50..100` | sets the custom charge limit |
| `hwsmc chargefull [cancel]` | charges to 100% once |
| `hwsmc perf on\|off\|status` | performance mode, on the charger and with at least 20% battery |
| `hwsmc fnpriority functions\|hotkeys\|status` | Fn key priority, shared with Huawei PC Manager in Windows |
| `hwsmc kbdtimeout 0\|5\|10\|15\|30\|60\|300` | keyboard backlight timeout in seconds, 0 for never |
| `hwsmc hud on\|off\|status` | on-screen indicators |
| `hwsmc chime on\|off\|status\|test` | charging sound |
| `hwsmc mic`, `hwsmc airplane` | same as F7 and F9 |
| `hwsmc micled 0\|1` | the microphone key's light |

## Indicator look

| Command | What it does |
|---|---|
| `hwsmc kbdhud test` | shows each indicator once |
| `hwsmc kbdhud clear\|regular` | glass style |
| `hwsmc kbdhud dim dark\|light 0..0.6` | how dark the layer behind it is |
| `hwsmc kbdhud dimpos under\|over` | puts that layer behind or on the glass |
| `hwsmc kbdhud variant N\|off\|default` | glass variant. `off` uses macOS's standard glass. |
| `hwsmc kbdhud explore [from] [to]` | cycles through the variants |

If a macOS update breaks the look of the indicators, try `hwsmc kbdhud variant off`.
