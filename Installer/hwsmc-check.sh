#!/bin/bash
# HuaweiSMC full sanity check (kext + VirtualSMC fork + helper + settings pane)
#
#   hwsmc check        (installed by HuaweiSMC.pkg; or: bash hwsmc-check.sh)
#
# Part 1 checks everything on its own (read-only).
# Part 2 asks you to press a few keys and confirms what happened.
# Part 3 (optional) sleeps the Mac and checks everything again after waking.
# The report is saved to your Desktop. Nothing is changed, except what the
# keys you press do (mute, airplane mode, performance mode), and each of
# those is pressed twice so it ends up as it was.

REPORT="$HOME/Desktop/hwsmc-check-$(date +%Y%m%d-%H%M%S).txt"
PASS=0; WARN=0; FAIL=0; SKIP=0

say()   { echo "$*" | tee -a "$REPORT"; }
pass()  { PASS=$((PASS+1)); say "  ✅ PASS  $*"; }
warn()  { WARN=$((WARN+1)); say "  ⚠️  WARN  $*"; }
fail()  { FAIL=$((FAIL+1)); say "  ❌ FAIL  $*"; }
skip()  { SKIP=$((SKIP+1)); say "  ⏭  SKIP  $*"; }
title() { say ""; say "== $* =="; }

ask_yn() {   # ask_yn "question" -> 0 for yes
    local a
    while true; do
        read -r -p "  → $1 [y/n] " a
        case "$a" in y|Y) return 0 ;; n|N) return 1 ;; esac
    done
}
pause() { read -r -p "  → $1 (press Enter) " _; }

# --- reading hwsmc status ------------------------------------------------------
S=""
snap() { S=$(hwsmc status 2>/dev/null); }
# top-level "key: value"
val() { printf '%s\n' "$S" | sed -n "s/^$1: //p" | head -n 1; }
# value inside a { ... } block: key = value;
sub() { printf '%s\n' "$S" | grep -m1 -E "^[[:space:]]+\"?$1\"? = " | sed -E 's/.*= //; s/;$//; s/"//g'; }

# --- helper crash detection ----------------------------------------------------
helper_pid() { launchctl list | awk '/com\.local\.hwsmc/ {print $1; exit}'; }
HPID=""
mark_helper() { HPID=$(helper_pid); }
check_helper() {   # check_helper "what was just done"
    local now; now=$(helper_pid)
    if [ -z "$now" ] || [ "$now" = "-" ]; then
        fail "helper not running after $1"
    elif [ -n "$HPID" ] && [ "$now" != "$HPID" ]; then
        fail "helper crashed during $1 (pid $HPID → $now); see ~/Library/DiagnosticReports"
    else
        pass "helper survived $1 (pid $now)"
    fi
    HPID=$now
}
# Wi-Fi power: prints On / Off
wifi_dev() { networksetup -listallhardwareports | awk '/Wi-Fi/{getline; print $2; exit}'; }
wifi_power() { local d; d=$(wifi_dev); [ -n "$d" ] && networksetup -getairportpower "$d" | awk '{print $NF}'; }

# wait until a top-level counter changes (max $2 seconds)
wait_change() {   # wait_change key old seconds -> prints new value
    local key=$1 old=$2 max=${3:-15} i=0 v
    while [ $i -lt $((max*2)) ]; do
        snap; v=$(val "$key")
        if [ -n "$v" ] && [ "$v" != "$old" ]; then echo "$v"; return 0; fi
        sleep 0.5; i=$((i+1))
    done
    echo "$old"; return 1
}

say "HuaweiSMC sanity check — $(date)"
say "macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)), $(sysctl -n hw.model)"

if ! command -v hwsmc >/dev/null 2>&1; then
    say "❌ hwsmc isn't installed (install HuaweiSMC.pkg first)."; exit 1
fi
snap
if [ -z "$(val build)" ]; then
    say "❌ The HuaweiSMC kext isn't loaded (hwsmc status shows nothing)."; exit 1
fi

###############################################################################
say ""; say "########## Part 1: automatic checks ##########"
###############################################################################

title "Versions"
KB=$(val build)
KL=$(kmutil showloaded 2>/dev/null | grep -i com.local.HuaweiSMC | sed -E 's/.*\(([^)]*)\).*/\1/' | head -n 1)
say "  kext reports $KB, macOS loaded ${KL:-?}"
[ "$KB" = "$KL" ] && pass "kext version matches what macOS loaded" || warn "kext version and loaded version differ"
HV=$(hwsmc version 2>/dev/null | awk '{print $2}')
PV=$(plutil -extract CFBundleShortVersionString raw /Library/PreferencePanes/HuaweiSMC.prefPane/Contents/Info.plist 2>/dev/null)
say "  helper ${HV:-?}, settings pane ${PV:-?}"
[ -n "$HV" ] && [ "$HV" = "$PV" ] && pass "helper and pane are from the same installer" || warn "helper and pane versions differ (reinstall HuaweiSMC.pkg)"
pkgutil --pkg-info com.local.HuaweiSMCGUI >/dev/null 2>&1 && pass "installer receipt present" || warn "no installer receipt (installed by hand?)"

title "Installed files"
for f in "/Library/PreferencePanes/HuaweiSMC.prefPane" \
         "/Library/Application Support/HuaweiSMC/HuaweiSMC Helper.app" \
         "/Library/Application Support/HuaweiSMC/uninstall.sh" \
         "/Library/Application Support/HuaweiSMC/hwsmc-check.sh" \
         "/Library/LaunchAgents/com.local.hwsmc.plist"; do
    [ -e "$f" ] && pass "$f" || fail "missing: $f"
done
[ -L /usr/local/bin/hwsmc ] && pass "/usr/local/bin/hwsmc links to the helper" || warn "/usr/local/bin/hwsmc isn't the installer's link"
for b in "/Library/PreferencePanes/HuaweiSMC.prefPane" "/Library/Application Support/HuaweiSMC/HuaweiSMC Helper.app"; do
    codesign --verify --deep "$b" 2>/dev/null && pass "signature intact: $(basename "$b")" || fail "signature broken: $(basename "$b") (reinstall)"
done
[ -e "$HOME/Library/LaunchAgents/com.local.hwsmc.plist" ] && warn "old per-user LaunchAgent still present (the installer should have removed it)"

title "Helper"
LINE=$(launchctl list 2>/dev/null | grep com.local.hwsmc)
PID=$(echo "$LINE" | awk '{print $1}')
if [ -n "$PID" ] && [ "$PID" != "-" ]; then
    pass "helper running (pid $PID)"
    [ "$(val helper-pid)" = "$PID" ] && pass "kext knows the helper (helper-pid matches)" || warn "helper-pid in the kext ($(val helper-pid)) differs from the running helper"
else
    fail "helper not running: $LINE"
fi
LOG="$HOME/Library/Logs/hwsmc.log"
if [ -f "$LOG" ]; then
    grep -q "notifications: allowed" "$LOG" && pass "notifications allowed" || warn "notifications not allowed (System Settings → Notifications → HuaweiSMC)"
    ERRS=$(tail -n 300 "$LOG" | grep -ci "fail")
    [ "$ERRS" = "0" ] && pass "no failures in the last 300 log lines" || warn "$ERRS lines with 'fail' in the helper log (see $LOG)"
else
    warn "no helper log yet ($LOG)"
fi

title "Kext core"
[ "$(val ec-direct)" = "1" ] && pass "direct EC access ($(val ec-path))" || fail "no direct EC access"
[ "$(val wake-notifier)" = "1" ] && pass "sleep/wake notifier registered" || fail "no sleep/wake notifier"
[ "$(val globe-mode)" = "FnTap" ] && pass "Globe on Fn tap" || warn "globe-mode is $(val globe-mode)"
FD=$(val fnlock-desired); FS=$(val fnlock-state); FK=$(val fkeymode-macos)
say "  macOS F-key setting $FK, Fn-lock wanted $FD, EC has $FS"
[ "$FD" = "$FS" ] && pass "Fn-lock follows macOS's F-key setting" || fail "Fn-lock differs from the macOS setting"
[ "$(val fn-priority)" = "functions" ] && pass "Fn key priority: functions" || warn "Fn key priority is $(val fn-priority) (macOS's F-key setting acts reversed)"
CALLFAIL=$(printf '%s\n' "$S" | grep -E "fail=[1-9]" )
[ -z "$CALLFAIL" ] && pass "no failed EC/ACPI calls" || warn "some calls failed:"$'\n'"$CALLFAIL"
[ "$(val smc-submitted)" = "1" ] && [ "$(val smc-submit-ret)" = "0" ] && pass "SMC keys registered with VirtualSMC ($(val smc-keys) keys)" || fail "SMC keys not registered"

title "Sensors"
FL=$(val fan-left-rpm); FR=$(val fan-right-rpm)
say "  fans $FL / $FR rpm"
[ -n "$FL" ] && [ "$FL" -le 6000 ] 2>/dev/null && pass "fan readings plausible" || fail "fan readings missing or implausible"
CPU=$(sub cpu); DDR=$(sub ddr); MB=$(sub mainboard); BT=$(sub battery)
say "  CPU $CPU °C, memory $DDR °C, mainboard $MB °C, battery $BT °C"
TOK=1
for t in "$CPU" "$DDR" "$MB" "$BT"; do
    if ! [ "$t" -ge 10 ] 2>/dev/null || ! [ "$t" -le 105 ] 2>/dev/null; then TOK=0; fi
done
[ $TOK = 1 ] && pass "temperatures plausible" || fail "a temperature is missing or implausible"

title "Power and battery"
ONAC=0; pmset -g batt | grep -q "AC Power" && ONAC=1
PCT=$(pmset -g batt | grep -Eo '[0-9]+%' | head -n 1 | tr -d %)
say "  on AC: $ONAC, battery $PCT%"
PORT=$(sub charger-port); W=$(val charger-watts)
if [ $ONAC = 1 ]; then
    [ "$PORT" = "upper" ] || [ "$PORT" = "lower" ] && pass "charger on the $PORT port, $W W" || fail "on AC but no charger port detected"
    AW=$(ioreg -rw0 -c AppleSmartBattery | grep -o '"AdapterDetails" = {[^}]*' | grep -o '"Watts"=[0-9]*' | cut -d= -f2)
    [ "$AW" = "$W" ] && pass "macOS sees the same charger wattage ($AW W)" || warn "macOS shows ${AW:-?} W, kext ${W} W (System Information updates on Cmd-R)"
else
    [ "$PORT" = "none" ] && pass "on battery, no charger port" || warn "on battery but charger-port is $PORT"
    MW=$(sub battery-mw)
    [ "$MW" -lt 0 ] 2>/dev/null && pass "battery power $MW mW (discharging)" || warn "battery power on battery is $MW"
fi
CELLS=$(ioreg -rw0 -c AppleSmartBattery | grep -o '"CellVoltage"=([^)]*)')
say "  macOS: $CELLS"
echo "$CELLS" | grep -qE '\(4[0-9]{3},[34][0-9]{3},[34][0-9]{3}\)|\([34][0-9]{3},[34][0-9]{3},[34][0-9]{3}\)' && pass "real cell voltages reach macOS" || warn "cell voltages look like placeholders"
TEMPK=$(ioreg -rw0 -c AppleSmartBattery | grep -o '"Temperature" = [0-9]*' | awk '{print $3}')
[ -n "$TEMPK" ] && [ "$TEMPK" != "2931" ] && pass "real battery temperature reaches macOS ($TEMPK dK)" || warn "battery temperature may be a placeholder ($TEMPK)"
MAN=$(sub manufactured)
[ -n "$MAN" ] && pass "battery details readable (manufactured $MAN, health $(sub health-pct)%)" || warn "battery details missing"

title "Charging"
CC=$(val charge-control); CS=$(val charge-start-pct); CE=$(val charge-stop-pct); ST=$(val charge-limit-store)
say "  custom limit: ${CC:-0} (0 = off), EC thresholds $CS/$CE, store: $ST"
if [ "${CC:-0}" -gt 0 ] 2>/dev/null; then
    if [ "$CC" = "100" ]; then ES=95; else ES=$((CC-5)); fi
    [ "$CS" = "$ES" ] && [ "$CE" = "$CC" ] && pass "EC thresholds match the custom limit" || fail "EC thresholds $CS/$CE don't match the limit $CC"
    echo "$ST" | grep -q nvram && ! echo "$ST" | grep -q failed && pass "limit stored in NVRAM ($ST)" || warn "limit not in NVRAM ($ST): the helper re-applies it at login"
else
    pass "custom limit off: macOS manages charging"
fi
SRC=$(ioreg -rw0 -c HuaweiSMCWMI -l | grep -o '"macos-charge-limit-source" = "[^"]*"' | sed 's/.*= //; s/"//g')
[ "$SRC" = "SMCBatteryManager" ] && pass "kext reads macOS's charge-limit state from the fork" || warn "kext can't find the fork's battery driver (macos-charge-limit-source: ${SRC:-none})"
FORK=$(ioreg -rw0 -c SMCBatteryManager -l | grep '"ChargeLimit"')
echo "$FORK" | grep -q '"Supported"=Yes' && pass "VirtualSMC fork: charge limit supported" || fail "VirtualSMC fork doesn't report charge-limit support"
say "  fork status: $(echo "$FORK" | grep -o '"Status"="[^"]*"')"
ESOC=$(echo "$FORK" | grep -o '"ECStateOfCharge"=[0-9]*' | cut -d= -f2)
[ -n "$ESOC" ] && say "  EC's own charge level: $ESOC% (macOS shows $PCT%)"

title "Settings"
say "  keyboard backlight timeout $(val kbd-backlight-timeout) s, performance mode $(val perf-mode)"
say "  on-screen indicators $(val hud-enabled), charging sound $(val chime-enabled) (1 = on)"
[ "$(val events-total)" != "" ] && pass "event counters available"

title "CPU tuning"
if launchctl print system/com.local.hwsmc.cpud >/dev/null 2>&1; then
    pass "CPU tuning service (hwsmc-cpud) is loaded"
else
    fail "CPU tuning service isn't loaded (reinstall HuaweiSMC.pkg)"
fi
CST=$(ioreg -rw0 -c HuaweiSMCWMI -l | grep -o '"cpu-status" = .*' | head -n 1)
CSTATE=$(echo "$CST" | grep -o '\\"state\\":\\"[a-zA-Z]*' | sed 's/.*:\\"//')
[ -z "$CSTATE" ] && CSTATE=$(echo "$CST" | grep -o '"state":"[a-zA-Z]*' | sed 's/.*:"//')
case "$CSTATE" in
    ok) pass "AMD kexts found and usable" ;;
    noKext|noSMCAMD|oldKext) warn "AMD kexts missing or too old ($CSTATE): CPU tuning stays off" ;;
    "") warn "no CPU tuning status yet (kext 0.5.0+ and the service are needed)" ;;
    *) warn "CPU tuning state: $CSTATE" ;;
esac
say "  log: /Library/Logs/hwsmc-cpud.log"

###############################################################################
say ""; say "########## Part 2: keys (you press, the script checks) ##########"
###############################################################################
say "  Keep this Terminal window in front between steps."

title "Fn tap → Globe"
snap; G0=$(val globe-sent)
pause "Tap Fn once on its own (the emoji picker should open), close it with Esc, then come back here"
snap; G1=$(val globe-sent)
[ "$G1" != "$G0" ] && pass "Globe sent ($G0 → $G1)" || fail "no Globe key press counted"
ask_yn "Did the emoji picker open?" && pass "emoji picker opened" || fail "emoji picker didn't open"
pause "Press Fn+F3 twice (backlight on and off again), so the Fn-lock is released after the tap"

title "Microphone mute (F7)"
mark_helper; snap; M0=$(val events-micmute); MUTE0=$(printf '%s\n' "$S" | sed -n 's/^mic muted (macOS): //p')
say "  press F7 now (or Fn+F7, depending on your F-key setting)…"
M1=$(wait_change events-micmute "$M0" 15)
if [ "$M1" != "$M0" ]; then
    sleep 1; snap; MUTE1=$(printf '%s\n' "$S" | sed -n 's/^mic muted (macOS): //p')
    [ "$MUTE1" != "$MUTE0" ] && pass "mic mute toggled ($MUTE0 → $MUTE1), LED value $(val mic-led)" || fail "key seen but macOS mute didn't change"
    ask_yn "Did the F7 LED change?" && pass "mic LED follows" || fail "mic LED didn't follow"
    ask_yn "Did the on-screen indicator (top right) show 'Microphone — Muted' with a crossed-out mic?" && pass "mute indicator" || fail "no mute indicator"
    say "  press it again to unmute…"; wait_change events-micmute "$M1" 15 >/dev/null
    sleep 1; snap; MUTE2=$(printf '%s\n' "$S" | sed -n 's/^mic muted (macOS): //p')
    [ "$MUTE2" = "$MUTE0" ] && pass "mic back as it was ($MUTE2)" || fail "mic didn't switch back (now $MUTE2)"
    ask_yn "Did the indicator show 'Microphone — Unmuted'?" && pass "unmute indicator" || fail "no unmute indicator"
    check_helper "mic mute"
else
    fail "F7 not seen within 15 s"
fi

title "Airplane mode (F9)"
mark_helper; WIFI0=$(wifi_power); snap; A0=$(val events-airplane)
say "  Wi-Fi is ${WIFI0:-unknown} now. The first time, macOS may ask to let HuaweiSMC use Bluetooth: click Allow."

say "  press F9 (or Fn+F9) now…"
A1=$(wait_change events-airplane "$A0" 15)
if [ "$A1" != "$A0" ]; then
    pass "airplane key seen"
    sleep 3
    check_helper "airplane mode on"
    [ "$(wifi_power)" = "Off" ] && pass "Wi-Fi is off" || fail "Wi-Fi still $(wifi_power)"
    ask_yn "Did Bluetooth turn off, with the indicator showing 'Airplane Mode — On'?" && pass "Bluetooth off, indicator shown" || fail "Bluetooth/indicator problem"
    say "  press it again to turn them back on…"; wait_change events-airplane "$A1" 15 >/dev/null
    sleep 5
    check_helper "airplane mode off"
    [ "$(wifi_power)" = "${WIFI0:-On}" ] && pass "Wi-Fi back to ${WIFI0:-On}" || fail "Wi-Fi is $(wifi_power), was ${WIFI0:-On}"
    ask_yn "Is Bluetooth back on, with the indicator showing 'Airplane Mode — Off'?" && pass "Bluetooth restored" || fail "Bluetooth not restored"
else
    fail "F9 not seen within 15 s"
fi

title "Huawei key (F10)"
mark_helper; snap; H0=$(val events-huaweikey)
say "  press the Huawei key (F10 or Fn+F10) now…"
H1=$(wait_change events-huaweikey "$H0" 15)
if [ "$H1" != "$H0" ]; then
    sleep 3
    pgrep -f legacyLoader-x86_64 >/dev/null && pass "System Settings loaded the HuaweiSMC pane" || warn "no pane loader running"
    ask_yn "Did System Settings open on the HuaweiSMC page?" && pass "Huawei key opens the pane" || fail "Huawei key didn't open the pane"
    check_helper "Huawei key"
else
    fail "Huawei key not seen within 15 s"
fi

title "Settings pane"
ask_yn "In the pane: do the fan and temperature values change every couple of seconds?" && pass "pane updates live" || fail "pane values don't update"
ask_yn "Does 'macOS Battery Management' show Not Limiting / Holding / Overridden (not 'Status Unavailable')?" && pass "macOS status shown" || fail "macOS status unavailable in the pane"
ask_yn "Does the ⓘ next to Maximum Capacity open the battery sheet with real values?" && pass "battery sheet works" || fail "battery sheet problem"
ask_yn "Does the helper show 'Running' in the About section?" && pass "pane sees the helper" || fail "pane doesn't see the helper"

title "Performance mode (Fn+P)"
snap
if [ $ONAC = 1 ] && [ "${PCT:-0}" -ge 20 ] 2>/dev/null; then
    P0=$(val perf-mode); mark_helper
    pause "Come back to Terminal, then press Fn+P once"
    sleep 3; snap; P1=$(val perf-mode)
    [ "$P1" != "$P0" ] && pass "performance mode toggled ($P0 → $P1)" || fail "performance mode didn't change"
    ask_yn "Did the indicator show 'Performance Mode — On' once (and did the pane's switch follow)?" && pass "indicator shown, pane follows" || fail "indicator/pane problem"
    pause "Press Fn+P again to switch back"
    sleep 3; snap; [ "$(val perf-mode)" = "$P0" ] && pass "back to the previous mode" || warn "performance mode is now $(val perf-mode)"
    check_helper "performance mode"
else
    skip "needs the charger connected and at least 20% battery"
fi

title "NVRAM (optional, asks for your password)"
if ask_yn "Check the stored charge limit in NVRAM?"; then
    NV=$(sudo nvram 8C3F5E2A-4B1D-4E7A-9F60-48574D534D43:hwsmc-charge-limit 2>/dev/null)
    snap; CC=$(val charge-control)
    if [ "${CC:-0}" -gt 0 ] 2>/dev/null; then
        [ -n "$NV" ] && pass "NVRAM holds the limit: $NV" || fail "custom limit on, but nothing in NVRAM"
    else
        [ -z "$NV" ] && pass "custom limit off and NVRAM is clear" || warn "custom limit off, but NVRAM still has: $NV"
    fi
else
    skip "NVRAM check"
fi

###############################################################################
say ""; say "########## Part 3: sleep and wake (optional) ##########"
###############################################################################
if ask_yn "Put the Mac to sleep now and check everything after waking? (about 30 s)"; then
    snap; W0=$(val wakes)
    say "  sleeping in 3 s — wait ~15 s, then wake it with the power button or a key."
    sleep 3; pmset sleepnow >/dev/null
    say "  waiting for the wake…"
    W1=$(wait_change wakes "$W0" 600)
    sleep 5; snap
    [ "$W1" != "$W0" ] && pass "wake counted once ($W0 → $W1)" || fail "no wake counted"
    [ "$(val ec-direct)" = "1" ] && pass "EC access still works after wake" || fail "EC access lost after wake"
    [ "$(val fnlock-desired)" = "$(val fnlock-state)" ] && pass "Fn-lock still follows macOS after wake" || fail "Fn-lock wrong after wake"
    [ "$(val perf-mode)" = "0" ] && pass "performance mode off after sleep (like Windows)" || warn "performance mode still $(val perf-mode) after sleep"
    CF=$(printf '%s\n' "$S" | grep -E "fail=[1-9]")
    [ -z "$CF" ] && pass "no failed calls after wake" || warn "failed calls after wake:"$'\n'"$CF"
    G0=$(val globe-sent)
    pause "Tap Fn once (emoji picker), close it, then press Fn+F3 twice"
    snap; [ "$(val globe-sent)" != "$G0" ] && pass "Globe works after wake" || fail "Globe not sent after wake"
    LINE=$(launchctl list | grep com.local.hwsmc); PID=$(echo "$LINE" | awk '{print $1}')
    [ -n "$PID" ] && [ "$PID" != "-" ] && pass "helper still running after wake" || fail "helper not running after wake"
else
    skip "sleep test"
fi

###############################################################################
say ""; say "########## Summary ##########"
say "  ✅ $PASS passed   ⚠️  $WARN warnings   ❌ $FAIL failed   ⏭  $SKIP skipped"
say ""
say "Full status for reference:"
snap; printf '%s\n' "$S" >> "$REPORT"
echo ""
echo "Report saved to: $REPORT"
