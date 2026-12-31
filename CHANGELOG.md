# Changelog

Newest first. The HuaweiSMC kext has its own changelog.

## 1.1.13
- `hwsmc log` names Power Nap wakes and no longer calls them "unclear".

## 1.1.12
- `hwsmc log` shows when the shutdown cause was corrected.

## 1.1.11
- `hwsmc log` shows how the last session ended, and recognizes a forced power-off.

## 1.1.10
- `hwsmc log` explains wakes in plain words. Needs kext 0.7.0.

## 1.1.9
- New `hwsmc log` command.

## 1.1.8
- CPU Tuning applies your profile again when the charger is connected or removed.

## 1.1.7
- CPU Tuning explains when heat holds the Energy Profile back, and checks again until it's restored.

## 1.1.6
- CPU Tuning makes up for the lower power limits after sleep.
- A new install starts with *Recommended for this laptop* and the idle clock limit on.

## 1.1.5
- The idle clock limit works the same way as in RyzenStatus and uses much less processor time.
- Adjustable thresholds, Customize..., a switch for the idle limit, and a check of every applied value.
- New `hwsmc cpu` command.

## 1.1.0 to 1.1.4
- CPU Tuning, with its own background service. Needs kext 0.5.1.

## 1.0.0 to 1.0.31
- The settings pane, the background helper and the installer.
- On-screen indicators, the charging sound, notifications and the custom charge limit.
- Search words for System Settings, and `hwsmc check`.
