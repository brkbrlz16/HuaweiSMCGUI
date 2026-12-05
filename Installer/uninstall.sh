#!/bin/bash
# Removes the HuaweiSMC helper and settings pane (the kext stays in your EFI).
#   sudo "/Library/Application Support/HuaweiSMC/uninstall.sh"
if [ "$(id -u)" != "0" ]; then
    exec sudo "$0" "$@"
fi
CU=$(stat -f%Su /dev/console)
if [ -n "$CU" ] && [ "$CU" != "root" ]; then
    launchctl bootout "gui/$(id -u "$CU")/com.local.hwsmc" 2>/dev/null
fi
killall "System Settings" 2>/dev/null
rm -f /Library/LaunchAgents/com.local.hwsmc.plist
rm -f /usr/local/bin/hwsmc
rm -rf /Library/PreferencePanes/HuaweiSMC.prefPane
rm -rf "/Library/Application Support/HuaweiSMC"
pkgutil --forget com.local.HuaweiSMCGUI >/dev/null 2>&1
echo "HuaweiSMC helper and settings removed. A custom charge limit set earlier stays in NVRAM until you turn it off (or reset NVRAM)."
