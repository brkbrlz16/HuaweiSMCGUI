# CPU Tuning

Open it in **System Settings > HuaweiSMC > Power > CPU Tuning > Options...**

## Needed kexts

DrogaBox's **AMDRyzenCPUPowerManagement** and **SMCAMDProcessor**, 3.46.0 or later, installed together from the same
[release](https://github.com/DrogaBox/ryzenstatus-utils/releases). Once CPU Tuning works, you no longer need the
`-amdpnopchk` boot argument.

## Settings

| Setting | What it does |
|---|---|
| Energy Profile (EPP) | Performance, Balanced Perf, Balanced Power or Power Save |
| Package power limit (PPT) | How much power the processor may use |
| Boost (CPB) | Allows clocks above the base clock |
| Deep idle (CC6) | Lets idle cores switch off |
| Idle clock limit | Lowers the clock while the laptop is idle |
| cHTC temperature limit, maximum boost clock | Not available on the Ryzen 7 5800H, and the pane says so |

**Customize...** makes an editable copy of a preset. Profiles can be imported and exported in RyzenStatus' format.

## Idle clock limit

It works the way RyzenStatus does it. The load is read every 1.5 seconds and the graphics load every 10. The limit applies
once the readings settle at idle, and lifts at the first busier one.

You can change the "Idle below" (8%) and "Busy above" (85%) thresholds, pause the limit in Low Power Mode, or turn it off for
all profiles. When no profile uses it, nothing is checked.

**Stop Applying** ends CPU Tuning until you choose a profile again.

## When a profile applies

- When you choose it, at startup, after every wake, and when the charger is connected or removed.
- It's **held** while macOS Low Power Mode is on, if AMDRyzenLPMEnabler is loaded.
- It's **set aside** while Huawei's performance mode is on.

Each value is read back after it's applied. Anything different shows in orange and goes into
`/Library/Logs/hwsmc-cpud.log`.

## Things you may notice

- **"Power Save" after a hot start:** above 95 °C, the AMD kext holds the Energy Profile at Power Save until the processor is
  below 85 °C. The pane shows this in gray and checks again every 30 seconds.
- **Lower limits after sleep:** Huawei's firmware then holds two of the power limits at 80% of what's asked, until the next
  restart. CPU Tuning notices and asks for more, so that you still get your profile's limit.

## Checking it

```sh
hwsmc cpu            # once
hwsmc cpu --watch    # every second
```

This shows power, temperature, limits, clocks, load and the profile in force. It only reads.
