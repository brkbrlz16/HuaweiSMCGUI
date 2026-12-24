#!/bin/bash
# Removes the HuaweiSMC helper, CPU tuning service and settings pane (the kext
# stays in your EFI). CPU settings it applied stay until the next restart.
#   sudo "/Library/Application Support/HuaweiSMC/uninstall.sh" [--limit-off]
# --limit-off also turns a custom charge limit off first (the settings pane's
# Uninstall button uses it: without the pane there'd be no way to change it).
if [ "$(id -u)" != "0" ]; then
    exec sudo "$0" "$@"
fi
APP="/Library/Application Support/HuaweiSMC/HuaweiSMC Helper.app"
if [ "$1" = "--limit-off" ] && [ -x "$APP/Contents/MacOS/hwsmc" ]; then
    "$APP/Contents/MacOS/hwsmc" chargelimit off >/dev/null 2>&1
    sleep 1                                   # the kext clears NVRAM on its next tick
fi
launchctl bootout system/com.local.hwsmc.cpud 2>/dev/null     # lifts its clock limits
rm -f /Library/LaunchDaemons/com.local.hwsmc.cpud.plist
rm -f /Library/LaunchAgents/com.local.hwsmc.plist
rm -f /usr/local/bin/hwsmc
rm -rf /Library/PreferencePanes/HuaweiSMC.prefPane
pkgutil --forget com.local.HuaweiSMCGUI >/dev/null 2>&1
killall "System Settings" 2>/dev/null
echo "HuaweiSMC helper and settings removed. The kext stays in your EFI folder."
# Last: stopping the helper may also stop whatever started this script.
CU=$(stat -f%Su /dev/console)
rm -rf "/Library/Application Support/HuaweiSMC"
if [ -n "$CU" ] && [ "$CU" != "root" ]; then
    launchctl bootout "gui/$(id -u "$CU")/com.local.hwsmc" 2>/dev/null
fi
exit 0
