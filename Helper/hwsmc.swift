// hwsmc - user-space helper and command-line tool for HuaweiSMC.kext
//
// Built as "HuaweiSMC Helper.app" (so macOS shows its notifications natively,
// under the name HuaweiSMC) and linked as /usr/local/bin/hwsmc for the CLI.
//
//   hwsmc daemon            run as LaunchAgent: mic mute (Fn+F7), airplane (Fn+F9),
//                           Huawei key opens the settings pane, charger and
//                           performance notifications, mic LED follows mute
//   hwsmc status            show what the kext reports
//   hwsmc kbdtimeout N      backlight timeout: 0 (never), 5, 10, 15, 30, 60, 300 s
//   hwsmc micled 0|1        mic LED off / on
//   hwsmc chargelimit off|50..100   kext-enforced charge limit (overrides macOS's while on)
//   hwsmc perf on|off|status  Huawei performance mode (firmware: 54 W on AC, 45 W balanced)
//   hwsmc mic               toggle mic mute (same as Fn+F7)
//   hwsmc chargefull [cancel]  charge to 100% once, then the custom limit again (kext 0.4.7)
//   hwsmc airplane          toggle airplane mode (same as Fn+F9)
//   hwsmc cpu [--watch]     CPU power and tuning monitor; reads only while it runs
//   hwsmc log               shutdown and wake log (kext 0.6.0+)
//
// The daemon does not poll: it waits for kext messages and CoreAudio change events.

import Foundation
import AppKit
import IOKit
import IOKit.ps
import CoreAudio
import CoreWLAN
import UserNotifications

let HELPER_VERSION = "1.1.13"

// MARK: - Event codes (must match the kext)

let EV_MICMUTE: UInt32  = 0x287
let EV_AIRPLANE: UInt32 = 0x289
let EV_HUAWEIKEY: UInt32 = 0x28A
let EV_SLOWCHG: UInt32  = 0x296
let EV_PERF_OFF: UInt32 = 0x2A0
let EV_PERF_ON: UInt32  = 0x2A1
let EV_PERF_REFUSED: UInt32 = 0x2A6
let EV_CHARGELIMIT_CHANGED: UInt32 = 0xC001   // kext 0.4.3: limit changed (e.g. from System Settings)
let EV_FULL_STARTED: UInt32 = 0xC002          // kext 0.4.7: charging to full once
let EV_FULL_DONE: UInt32 = 0xC003             //   ...the battery is full, limit back on
let EV_FULL_ENDED: UInt32 = 0xC004            //   ...unplugged or cancelled, limit back on
let EV_REQ_UNINSTALL: UInt32 = 0xC101         // kext 0.4.7: the settings pane asks to uninstall
// iokit_vendor_specific_msg(0x101); the kext also publishes it as "event-message-type"
var eventMessageType: UInt32 = 0xE3FF_8101

let defaults = UserDefaults(suiteName: "com.local.hwsmc") ?? UserDefaults.standard

func hlog(_ s: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    FileHandle.standardError.write("[\(f.string(from: Date()))] \(s)\n".data(using: .utf8)!)
}

// MARK: - Kext access

func findService() -> io_service_t {
    return IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("HuaweiSMCWMI"))
}

func getProp(_ service: io_service_t, _ key: String) -> Any? {
    return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue()
}

@discardableResult
func setProp(_ key: String, _ value: Int) -> Bool {
    let svc = findService()
    guard svc != 0 else { hlog("HuaweiSMC kext not found"); return false }
    defer { IOObjectRelease(svc) }
    let r = IORegistryEntrySetCFProperty(svc, key as CFString, NSNumber(value: value))
    if r != KERN_SUCCESS { hlog("setting \(key)=\(value) failed (0x\(String(UInt32(bitPattern: r), radix: 16)))") }
    return r == KERN_SUCCESS
}

// MARK: - Battery

/// Battery charge in percent, as macOS shows it. nil if it can't be read
/// (then nothing is blocked).
func batteryPercent() -> Int? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for ps in list {
        guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
              (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
              let cur = d[kIOPSCurrentCapacityKey] as? Int,
              let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
        return cur * 100 / max
    }
    return nil
}

/// PC Manager's rule: performance mode needs at least this much battery.
/// The firmware enforces it too (event 0x2A6 on the charger below 20%);
/// the helper checks it as well, as a backup.
let PERF_MIN_BATTERY = 20

/// Ask the kext for a fresh snapshot (works with Diagnostics off too).
/// 2 = including the battery details (kext 0.4.3; older kexts treat any value the same).
func refreshSnapshot() {
    _ = setProp("HWSMC-Refresh", 2)
}

/// Battery percent and whether a charger is connected, as macOS sees them.
func powerInfo() -> (pct: Int?, onAC: Bool) {
    let pct = batteryPercent()
    var onAC = false
    if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
       let src = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
        onAC = (src as String) == kIOPSACPowerValue
    }
    return (pct, onAC)
}

// MARK: - Settings pane

let paneBundleID = "com.local.HuaweiSMC.prefpane"

func panePath() -> String? {
    let fm = FileManager.default
    for p in ["/Library/PreferencePanes/HuaweiSMC.prefPane",
              NSHomeDirectory() + "/Library/PreferencePanes/HuaweiSMC.prefPane"] where fm.fileExists(atPath: p) {
        return p
    }
    return nil
}

/// Opens the HuaweiSMC pane in System Settings. Returns false if it isn't installed.
/// (The x-apple.systempreferences URL with the pane's bundle ID only opens System
/// Settings for third-party panes; opening the installed pane file with System
/// Settings goes straight to it, like `open -b com.apple.systempreferences <pane>`.)
@discardableResult
func openSettingsPane() -> Bool {
    guard let path = panePath() else { return false }
    let pane = URL(fileURLWithPath: path)
    let ws = NSWorkspace.shared
    guard let settings = ws.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") else {
        return ws.open(pane)
    }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    ws.open([pane], withApplicationAt: settings, configuration: config) { _, error in
        if let e = error { hlog("opening the settings pane failed: \(e.localizedDescription)") }
    }
    return true
}

/// Huawei key (Fn+F10) without the settings pane: a one-shot status notification.
func showStatusNotification() {
    refreshSnapshot()
    let svc = findService()
    guard svc != 0 else { notify("HuaweiSMC", "The HuaweiSMC kext isn't loaded."); return }
    defer { IOObjectRelease(svc) }
    func num(_ k: String) -> Int? { (getProp(svc, k) as? NSNumber)?.intValue }

    let p = powerInfo()
    var battery = p.pct.map { "Battery \($0)%" } ?? "Battery"
    let power = getProp(svc, "power") as? [String: Any]
    func pw(_ k: String) -> Int? { (power?[k] as? NSNumber)?.intValue }
    if p.onAC {
        if let w = num("charger-watts"), w > 0 { battery += " · \(w) W charger" } else { battery += " · on AC" }
        if let port = power?["charger-port"] as? String, port != "none" { battery += " (\(port) port)" }
    } else {
        battery += " · on battery"
        if let sys = pw("system-mw"), sys > 0 {
            battery += String(format: " · using %.1f W", Double(sys) / 1000)
        }
    }

    var parts: [String] = []
    parts.append(num("perf-mode") == 1 ? "Performance mode" : "Balanced mode")
    if let t = getProp(svc, "temperatures-c") as? [String: Any], let c = (t["cpu"] as? NSNumber)?.intValue {
        parts.append("CPU \(c) °C")
    }
    if let l = num("fan-left-rpm"), let r = num("fan-right-rpm") {
        parts.append(l == 0 && r == 0 ? "fans off" : "fans \(l)/\(r) rpm")
    }
    if let ctl = num("charge-control"), ctl > 0 {
        parts.append("charge limit \(ctl)% (hwsmc)")
    } else if let stop = num("charge-stop-pct") {
        parts.append(stop >= 100 ? "no charge limit" : "charge limit \(stop)%")
    }
    notify("MateBook Status", parts.joined(separator: " · "), subtitle: battery, symbol: "laptopcomputer")
}

// MARK: - Notifications
//
// In the daemon (inside HuaweiSMC Helper.app) notifications go through
// UserNotifications, so they look and behave like any other Mac app's: the
// app icon (the Mac's own MacBook icon, copied in by the installer), grouped
// under "HuaweiSMC" in Notification Center, and configurable in System
// Settings > Notifications. Each one carries an SF Symbol image for the event.
// Clicking a notification opens the settings pane. The CLI, and the daemon if
// notifications aren't allowed, fall back to osascript.

var useNativeNotifications = false

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == ACTION_CHARGE_FULL {
            if !setProp("HWSMC-ChargeToFull", 1) { hlog("charge to full refused (kext older than 0.4.7, or no custom limit)") }
        } else {
            openSettingsPane()
        }
        completionHandler()
    }
}
let notificationDelegate = NotificationDelegate()
let CATEGORY_CHARGE_HOLD = "chargehold"
let ACTION_CHARGE_FULL = "chargefull"

func setupNotifications() {
    guard Bundle.main.bundleIdentifier != nil else { return }      // not running from the app bundle
    let center = UNUserNotificationCenter.current()
    center.delegate = notificationDelegate
    let full = UNNotificationAction(identifier: ACTION_CHARGE_FULL, title: "Charge to Full Now", options: [])
    center.setNotificationCategories([UNNotificationCategory(identifier: CATEGORY_CHARGE_HOLD, actions: [full],
                                                             intentIdentifiers: [], options: [])])
    center.requestAuthorization(options: [.alert, .sound]) { granted, error in
        DispatchQueue.main.async {
            useNativeNotifications = granted
            hlog("notifications: \(granted ? "allowed" : "not allowed")\(error.map { " (\($0.localizedDescription))" } ?? "")")
        }
    }
}

/// Renders an SF Symbol to a PNG for the notification (Apple's own symbol set).
/// Dark Mode right now (also when Light/Dark switches automatically).
func isDarkMode() -> Bool {
    if let app = NSApp {
        return app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
    return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
}

func symbolAttachment(_ name: String) -> UNNotificationAttachment? {
    // The icon is a picture made when the banner is posted, so it can't follow
    // later appearance changes; draw it for the appearance in use right now:
    // near-white in Dark Mode, near-black in Light Mode.
    let config = NSImage.SymbolConfiguration(pointSize: 96, weight: .regular)
        .applying(NSImage.SymbolConfiguration(hierarchicalColor: isDarkMode() ? NSColor(white: 0.93, alpha: 1)
                                                                              : NSColor(white: 0.16, alpha: 1)))
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil),
          let symbol = base.withSymbolConfiguration(config) else { return nil }
    let side = 256
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let sw = Double(symbol.size.width), sh = Double(symbol.size.height), box = Double(side) * 0.7
    let scale = min(box / sw, box / sh)
    let w = sw * scale, h = sh * scale
    symbol.draw(in: NSRect(x: (Double(side) - w) / 2, y: (Double(side) - h) / 2, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hwsmc-\(UUID().uuidString).png")
    do {
        try png.write(to: url)
        return try UNNotificationAttachment(identifier: name, url: url, options: nil)
    } catch {
        return nil
    }
}

func notify(_ title: String, _ text: String, subtitle: String? = nil, symbol: String? = nil, id: String? = nil,
            category: String? = nil) {
    if useNativeNotifications {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        if let sub = subtitle { content.subtitle = sub }
        content.threadIdentifier = id ?? "hwsmc"
        if let c = category { content.categoryIdentifier = c }
        if let sym = symbol, let a = symbolAttachment(sym) { content.attachments = [a] }
        // Same id replaces the previous banner of that kind (e.g. mode on -> off)
        let req = UNNotificationRequest(identifier: id ?? UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { error in
            if let e = error { hlog("notification failed: \(e.localizedDescription)") }
        }
        return
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    let esc = { (s: String) in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
    var script = "display notification \"\(esc(text))\" with title \"\(esc(title))\""
    if let sub = subtitle { script += " subtitle \"\(esc(sub))\"" }
    p.arguments = ["-e", script]
    try? p.run()
}

// MARK: - Microphone

func defaultInputDevice() -> AudioObjectID {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    var dev = AudioObjectID(0)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
    return dev
}

func inputAddr(_ selector: AudioObjectPropertySelector, _ element: UInt32) -> AudioObjectPropertyAddress {
    return AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeInput, mElement: element)
}

/// Elements (main, 1, 2) that have a settable property on this device.
func settableElements(_ dev: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [UInt32] {
    var out: [UInt32] = []
    for el in [kAudioObjectPropertyElementMain, 1, 2] {
        var a = inputAddr(selector, el)
        guard AudioObjectHasProperty(dev, &a) else { continue }
        var settable: DarwinBoolean = false
        if AudioObjectIsPropertySettable(dev, &a, &settable) == noErr && settable.boolValue {
            out.append(el)
        }
    }
    return out
}

func getMute(_ dev: AudioObjectID, _ el: UInt32) -> Bool? {
    var a = inputAddr(kAudioDevicePropertyMute, el)
    var v: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? (v != 0) : nil
}

func setMute(_ dev: AudioObjectID, _ el: UInt32, _ on: Bool) {
    var a = inputAddr(kAudioDevicePropertyMute, el)
    var v: UInt32 = on ? 1 : 0
    AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
}

func getVolume(_ dev: AudioObjectID, _ el: UInt32) -> Float32? {
    var a = inputAddr(kAudioDevicePropertyVolumeScalar, el)
    var v: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? v : nil
}

func setVolume(_ dev: AudioObjectID, _ el: UInt32, _ v: Float32) {
    var a = inputAddr(kAudioDevicePropertyVolumeScalar, el)
    var val = v
    AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &val)
}

/// Is the default input muted? Uses the mute property if the device has one,
/// otherwise treats input volume 0 as muted.
func micIsMuted() -> Bool {
    let dev = defaultInputDevice()
    guard dev != 0 else { return false }
    let muteEls = settableElements(dev, kAudioDevicePropertyMute)
    if let el = muteEls.first, let m = getMute(dev, el) { return m }
    let volEls = settableElements(dev, kAudioDevicePropertyVolumeScalar)
    let vols = volEls.compactMap { getVolume(dev, $0) }
    guard !vols.isEmpty else { return false }
    return (vols.max() ?? 1) <= 0.0001
}

func toggleMic() {
    let dev = defaultInputDevice()
    guard dev != 0 else { hlog("no default input device"); return }
    let muteEls = settableElements(dev, kAudioDevicePropertyMute)
    if !muteEls.isEmpty {
        let muted = getMute(dev, muteEls[0]) ?? false
        for el in muteEls { setMute(dev, el, !muted) }
        hlog("mic \(muted ? "unmuted" : "muted") (mute property)")
    } else {
        let volEls = settableElements(dev, kAudioDevicePropertyVolumeScalar)
        guard !volEls.isEmpty else { hlog("input device has no mute or volume control"); return }
        let current = volEls.compactMap { getVolume(dev, $0) }.max() ?? 0
        if current > 0.0001 {
            defaults.set(Double(current), forKey: "savedInputVolume")
            for el in volEls { setVolume(dev, el, 0) }
            hlog("mic muted (volume 0, saved \(current))")
        } else {
            let restore = Float32(defaults.object(forKey: "savedInputVolume") as? Double ?? 0.75)
            for el in volEls { setVolume(dev, el, restore) }
            hlog("mic unmuted (volume \(restore))")
        }
    }
    updateMicLED()
    let muted = micIsMuted()
    if isDaemon && hudOn() {
        HUD.shared.showStatus(symbol: muted ? "mic.slash.fill" : "mic.fill", title: "Microphone",
                              state: muted ? "Muted" : "Unmuted")
    } else if muted {       // indicators off, or hwsmc mic from Terminal (it quits before a HUD could show)
        notify("Microphone Muted", "Apps can't hear you until you press the mute key again.",
               symbol: "mic.slash.fill", id: "mic")
    } else {
        notify("Microphone Unmuted", "Apps can hear you again.", symbol: "mic.fill", id: "mic")
    }
}

var lastLED: Int = -1
func updateMicLED() {
    let on = micIsMuted() ? 1 : 0
    if on != lastLED {
        if setProp("HWSMC-MicLED", on) { lastLED = on }
    }
}

/// Watch the default input device (and its mute/volume) so the LED follows
/// mutes from anywhere (Control Center, apps). Event-driven, no polling.
var watchedDevices = Set<AudioObjectID>()
func watchMic() {
    let dev = defaultInputDevice()
    if dev != 0 && !watchedDevices.contains(dev) {
        watchedDevices.insert(dev)
        for sel in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
            for el in [kAudioObjectPropertyElementMain, 1, 2] {
                var a = inputAddr(sel, el)
                if AudioObjectHasProperty(dev, &a) {
                    AudioObjectAddPropertyListenerBlock(dev, &a, DispatchQueue.main) { _, _ in updateMicLED() }
                }
            }
        }
    }
    updateMicLED()
}

func watchDefaultInputChanges() {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                       mScope: kAudioObjectPropertyScopeGlobal,
                                       mElement: kAudioObjectPropertyElementMain)
    AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, DispatchQueue.main) { _, _ in
        watchMic()
    }
}

// MARK: - Airplane mode (Wi-Fi + Bluetooth)

typealias BTGetPower = @convention(c) () -> Int32
typealias BTSetPower = @convention(c) (Int32) -> Void
let btHandle = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY)
let btGet: BTGetPower? = {
    guard let h = btHandle, let s = dlsym(h, "IOBluetoothPreferenceGetControllerPowerState") else { return nil }
    return unsafeBitCast(s, to: BTGetPower.self)
}()
let btSet: BTSetPower? = {
    guard let h = btHandle, let s = dlsym(h, "IOBluetoothPreferenceSetControllerPowerState") else { return nil }
    return unsafeBitCast(s, to: BTSetPower.self)
}()

func toggleAirplane() {
    // Needs NSBluetoothAlwaysUsageDescription in Info.plist (1.0.10): without it,
    // macOS ends the app the moment it reads the Bluetooth state (1.0-1.0.9).
    hlog("airplane key")
    let wifi = CWWiFiClient.shared().interface()
    let wifiOn = wifi?.powerOn() ?? false
    let btOn = (btGet?() ?? 0) != 0
    let inAirplane = defaults.bool(forKey: "airplane")

    if !inAirplane {
        defaults.set(wifiOn, forKey: "savedWifi")
        defaults.set(btOn, forKey: "savedBT")
        defaults.set(true, forKey: "airplane")
        do { try wifi?.setPower(false) } catch { hlog("Wi-Fi off failed: \(error)") }
        btSet?(0)
        hlog("airplane ON (Wi-Fi was \(wifiOn), Bluetooth was \(btOn))")
        if isDaemon && hudOn() { HUD.shared.showStatus(symbol: "airplane", title: "Airplane Mode", state: "On") }
        else { notify("Airplane Mode On", "Wi-Fi and Bluetooth are off.", symbol: "airplane", id: "airplane") }
    } else {
        var w = defaults.bool(forKey: "savedWifi")
        var b = defaults.bool(forKey: "savedBT")
        if !w && !b { w = true; b = true }        // nothing was on: turn both on
        defaults.set(false, forKey: "airplane")
        if w { do { try wifi?.setPower(true) } catch { hlog("Wi-Fi on failed: \(error)") } }
        if b { btSet?(1) }
        hlog("airplane OFF (restored Wi-Fi \(w), Bluetooth \(b))")
        if isDaemon && hudOn() { HUD.shared.showStatus(symbol: "airplane", title: "Airplane Mode", state: "Off", dimmedIcon: true) }
        else { notify("Airplane Mode Off", "Wi-Fi and Bluetooth are restored.", symbol: "wifi", id: "airplane") }
    }
}

// MARK: - Daemon

/// Some events arrive twice (the firmware's STUB method and the EC both announce
/// a performance mode change) or repeatedly (a charger renegotiating). Suppress
/// repeats of the same code within a short window.
var lastEventTime: [UInt32: Date] = [:]
func isRepeat(_ code: UInt32) -> Bool {
    let window: TimeInterval
    switch code {
    case EV_PERF_ON, EV_PERF_OFF, EV_PERF_REFUSED: window = 3
    case EV_SLOWCHG: window = 30
    case EV_HUAWEIKEY: window = 1
    default: return false
    }
    let now = Date()
    if let last = lastEventTime[code], now.timeIntervalSince(last) < window { return true }
    lastEventTime[code] = now
    return false
}

var perfRevertedAt: Date?

/// Performance mode changes show as a HUD (a notification with the
/// indicators off), except while System Settings is in front: then the change
/// came from the pane, whose switch already shows it.
func showPerfStatus(symbol: String, state: String, dimmedIcon: Bool = false,
                    noteTitle: String, noteText: String) {
    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" { return }
    if hudOn() {
        HUD.shared.showStatus(symbol: symbol, title: "Performance Mode", state: state, dimmedIcon: dimmedIcon)
    } else {
        notify(noteTitle, noteText, symbol: symbol, id: "perf")
    }
}

func handleEvent(_ code: UInt32) {
    hlog(String(format: "event 0x%x", code))
    if isRepeat(code) { hlog("  (repeat, ignored)"); return }
    switch code {
    case EV_MICMUTE:  toggleMic()
    case EV_AIRPLANE: toggleAirplane()
    case EV_HUAWEIKEY:
        // In GlobeKey=HuaweiKey mode this key is the Globe key; leave it alone.
        let svc = findService()
        let globe = svc != 0 ? (getProp(svc, "globe-mode") as? String) : nil
        if svc != 0 { IOObjectRelease(svc) }
        if globe == "HuaweiKey" { return }
        if !openSettingsPane() { showStatusNotification() }
    case EV_SLOWCHG:
        // Give the EC a few seconds to settle on the charger's wattage.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            refreshSnapshot()
            var watts = 0
            let svc = findService()
            if svc != 0 {
                if let w = getProp(svc, "charger-watts") as? NSNumber { watts = w.intValue }
                IOObjectRelease(svc)
            }
            if watts == 0 {
                notify("Not Charging", "This charger isn't supplying power. Your Mac is running on battery.",
                       symbol: "bolt.slash.fill", id: "charger")
            } else {
                notify("Slow Charger", "This \(watts) W charger charges slowly. Use a higher-wattage charger to charge at full speed.",
                       symbol: "powerplug", id: "charger")
            }
        }
    case EV_PERF_ON:
        // Fn+P bypasses `hwsmc perf on`, so apply the battery rule here too.
        if let pct = batteryPercent(), pct < PERF_MIN_BATTERY {
            hlog("  battery \(pct)%: below \(PERF_MIN_BATTERY)%, switching back to balanced")
            perfRevertedAt = Date()
            setProp("HWSMC-Perf", 0)
            showPerfStatus(symbol: "battery.25percent", state: "Needs at least \(PERF_MIN_BATTERY)% battery",
                           noteTitle: "Battery Too Low for Performance Mode",
                           noteText: "Performance mode needs at least \(PERF_MIN_BATTERY)% battery.")
            return
        }
        showPerfStatus(symbol: "gauge.with.dots.needle.67percent", state: "On",
                       noteTitle: "Performance Mode On",
                       noteText: "Your Mac can use up to 54 W while plugged in. The fans may run louder.")
    case EV_PERF_OFF:
        // Silent when it's our own revert from the battery rule.
        if let t = perfRevertedAt, Date().timeIntervalSince(t) < 5 { perfRevertedAt = nil; return }
        showPerfStatus(symbol: "gauge.with.dots.needle.33percent", state: "Off", dimmedIcon: true,
                       noteTitle: "Performance Mode Off",
                       noteText: "Your Mac is back to balanced power (up to 45 W).")
    case EV_PERF_REFUSED:
        // The firmware refuses on battery, and also on the charger below 20%.
        // Pick the message by charger state so it names the real reason.
        if powerInfo().onAC {
            showPerfStatus(symbol: "battery.25percent", state: "Needs at least \(PERF_MIN_BATTERY)% battery",
                           noteTitle: "Battery Too Low for Performance Mode",
                           noteText: "Performance mode needs at least \(PERF_MIN_BATTERY)% battery.")
        } else {
            showPerfStatus(symbol: "powerplug", state: "Connect to power to turn on",
                           noteTitle: "Connect to Power",
                           noteText: "Performance mode is available only while your Mac is plugged in.")
        }
    case EV_CHARGELIMIT_CHANGED:
        syncChargeLimitFromKext()
    case EV_FULL_STARTED:
        sawCharging = false
        let l = kextChargeLimit()
        notify("Charging to Full", "Your battery will charge to 100% this time. The \(l)% limit turns back on when it's full or when you unplug.",
               symbol: "battery.100percent.bolt", id: "chargefull")
    case EV_FULL_DONE:
        sawCharging = false
        notify("Fully Charged", "Your battery is charged. The \(kextChargeLimit())% limit is back on.",
               symbol: "battery.100percent", id: "chargefull")
    case EV_FULL_ENDED:
        sawCharging = false
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["chargefull"])
    case EV_REQ_UNINSTALL:
        runUninstaller()
    case 0xC010...0xC012:
        keyboardLevelChanged(Int(code - 0xC010))
    case 0xC030, 0xC031:                       // charging sound, switched in the settings pane
        setChime(code == 0xC031, tellKext: false)
        hlog("charging sound \(code == 0xC031 ? "on" : "off")")
    case 0xC020, 0xC021:                       // switched in the settings pane or with hwsmc hud
        setHUD(code == 0xC021, tellKext: false)
        hlog("on-screen indicators \(code == 0xC021 ? "on" : "off")")
    default: break
    }
}

var notifyPort: IONotificationPortRef?
var retainedTimer: DispatchSourceTimer?
var interestNotification: io_object_t = 0

func attachToKext() -> Bool {
    let svc = findService()
    guard svc != 0 else { return false }
    if let t = getProp(svc, "event-message-type") as? NSNumber { eventMessageType = t.uint32Value }

    notifyPort = IONotificationPortCreate(kIOMainPortDefault)
    IONotificationPortSetDispatchQueue(notifyPort, DispatchQueue.main)
    let cb: IOServiceInterestCallback = { _, _, messageType, messageArgument in
        if messageType == eventMessageType {
            let code = UInt32(truncatingIfNeeded: UInt(bitPattern: messageArgument))
            handleEvent(code)
        }
    }
    let r = IOServiceAddInterestNotification(notifyPort, svc, kIOGeneralInterest, cb, nil, &interestNotification)
    IOObjectRelease(svc)
    if r != KERN_SUCCESS { hlog("could not listen to the kext (0x\(String(UInt32(bitPattern: r), radix: 16)))"); return false }
    hlog(String(format: "listening to HuaweiSMC events (message type 0x%08x)", eventMessageType))
    setProp("HWSMC-HelperPID", Int(getpid()))
    restoreChargeLimit()
    kbdLastLevel = kextInt("kbd-backlight-level") ?? -1
    if kextInt("hud-enabled") != nil { setProp("HWSMC-HUD", hudOn() ? 1 : 0) }   // kext 0.4.9+
    if kextInt("chime-enabled") != nil { setProp("HWSMC-Chime", chimeOn() ? 1 : 0) } // kext 0.4.10+
    return true
}

func kextChargeLimit() -> Int {
    let svc = findService()
    guard svc != 0 else { return 0 }
    defer { IOObjectRelease(svc) }
    return (getProp(svc, "charge-control") as? NSNumber)?.intValue ?? 0
}

func kextInt(_ key: String) -> Int? {
    let svc = findService()
    guard svc != 0 else { return nil }
    defer { IOObjectRelease(svc) }
    return (getProp(svc, key) as? NSNumber)?.intValue
}

// MARK: - Charging On Hold

/// Like a MacBook holding its charge: when the battery has charged up to the
/// custom limit (not when it was plugged in already there), say so once, with
/// a "Charge to Full Now" button. Driven by macOS's power-source change
/// notifications, no polling.
var sawCharging = false
var powerSource: CFRunLoopSource?

func batteryIsCharging() -> Bool {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
    for ps in list {
        if let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
           (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType {
            return (d[kIOPSIsChargingKey] as? Bool) ?? false
        }
    }
    return false
}

/// True for a few seconds after a wake, timed from the kext's own wake count:
/// it learns of the wake before macOS tells apps, so this has no race.
/// (Asks the kext for fresh values; only called on rare events.)
func justWoke(within seconds: Int = 5) -> Bool {
    if Date().timeIntervalSince(lastWake) < Double(seconds) { return true }
    _ = setProp("HWSMC-Refresh", 1)
    guard let w = kextInt("wakes"), w > 0, let s = kextInt("seconds-since-wake") else { return false }
    return s < seconds
}

// MARK: - Charging sound

/// Plays the Mac's charging sound when power is connected, like a MacBook.
/// Driven by the same power-source notifications as Charging On Hold: no
/// polling. Not on wake (power plugged in while asleep) or at login.
/// Switch: settings pane (through the kext, 0.4.10+) or hwsmc chime on|off.
let chimePath = "/System/Library/CoreServices/PowerChime.app/Contents/Resources/connect_power.aif"
var lastOnAC: Bool?
var chimeSound: NSSound?

func chimeOn() -> Bool { defaults.object(forKey: "chimeEnabled") as? Bool ?? true }
func setChime(_ on: Bool, tellKext: Bool) {
    defaults.set(on, forKey: "chimeEnabled")
    defaults.synchronize()
    if tellKext { setProp("HWSMC-Chime", on ? 1 : 0) }
}
func playChime() {
    guard FileManager.default.fileExists(atPath: chimePath) else { hlog("charging sound not found"); return }
    chimeSound = NSSound(contentsOfFile: chimePath, byReference: true)
    chimeSound?.play()
}

func checkChargeHold() {
    let (pct, onAC) = powerInfo()
    if let was = lastOnAC, !was, onAC, chimeOn(), !justWoke() {
        hlog("power connected: charging sound")
        playChime()
    }
    lastOnAC = onAC
    if !onAC { sawCharging = false; return }
    if batteryIsCharging() { sawCharging = true; return }
    guard sawCharging, let p = pct else { return }
    let limit = kextChargeLimit()
    guard limit >= 50, limit < 100, kextInt("charge-to-full") != 1,
          p >= limit - 3, p <= limit + 3 else { return }
    sawCharging = false
    hlog("charging on hold at \(p)% (limit \(limit)%)")
    notify("Charging On Hold", "Your battery is held at \(limit)% to extend its lifespan.",
           symbol: "battery.75percent", id: "chargefull", category: CATEGORY_CHARGE_HOLD)
}

func watchChargeHold() {
    let cb: IOPowerSourceCallbackType = { _ in checkChargeHold() }
    guard let src = IOPSNotificationCreateRunLoopSource(cb, nil)?.takeRetainedValue() else {
        hlog("could not watch power sources"); return
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
    powerSource = src
    sawCharging = batteryIsCharging()
    lastOnAC = powerInfo().onAC
}

// MARK: - Keyboard brightness HUD

/// F3 changes the backlight inside the EC; macOS never hears about it, so its
/// own brightness indicator can't appear. This draws one in the same place
/// and style as macOS 26's (measured from its volume indicator), AppKit only.
var lastWake = Date.distantPast
var kbdLastLevel = -1
var kbdTimedOut = false
var kbdLevelBeforeTimeout = -1

/// The EC also sets the level to 0 when the inactivity timeout turns the light
/// off, and back when you type. Neither is an F3 press, so no indicator then.
var kbdLastChange = Date.distantPast

/// The level you chose, as it was when the Mac went to sleep (if the light
/// had timed out, the level it had before). The EC lights the keyboard at
/// high for a moment on every wake, so the level seen around a wake isn't it.
var kbdChosenAtSleep = -1
var kbdHUDShownAt = Date.distantPast

func noteKbdLevelAtSleep() {
    kbdChosenAtSleep = kbdTimedOut ? kbdLevelBeforeTimeout : kbdLastLevel
}

/// Once after each wake, when the kext's quiet window is over: take the level
/// the kext saw while it was quiet (its cached value, no EC read). If the light
/// is off now but you had it on, treat it like the inactivity timeout, so the
/// light coming back when you type shows no indicator.
func syncKbdLevelAfterWake() {
    guard kbdLastChange < lastWake, let now = kextInt("kbd-backlight-level") else { return }
    let before = kbdLastLevel
    kbdLastLevel = now
    if now == 0, kbdChosenAtSleep > 0 {
        kbdTimedOut = true
        kbdLevelBeforeTimeout = kbdChosenAtSleep
    } else {
        kbdTimedOut = false
    }
    hlog("keyboard backlight after wake: \(before) -> \(now), chosen before sleep \(kbdChosenAtSleep) (no indicator)")
}

func keyboardLevelChanged(_ level: Int) {
    let before = kbdLastLevel
    kbdLastLevel = level
    _ = setProp("HWSMC-Refresh", 1)                 // current timeout, also with Diagnostics off
    let timeout = kextInt("kbd-backlight-timeout") ?? 0
    // F3 never reaches macOS as a key press, but every F3 press changes the
    // level: the EC's idle time is the shorter of "since the last key macOS
    // saw" and "since the last level change".
    let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    let idle = min(sinceKey, Date().timeIntervalSince(kbdLastChange))
    kbdLastChange = Date()
    if level == 0, timeout > 0, idle >= Double(timeout) - 2 {
        kbdTimedOut = true
        kbdLevelBeforeTimeout = before
        hlog("keyboard backlight off (inactivity timeout, idle \(Int(idle)) s)")
        return
    }
    // The light coming back on right after a key macOS saw is the EC waking it
    // up (after the inactivity timeout, or off after a wake), never F3: F3
    // itself doesn't reach macOS. This needs no remembered levels, so it
    // can't go stale. (The kext reads the level every 0.5 s, hence 2 s.)
    let sinceInput = min(sinceKey,
                         CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .flagsChanged))
    if level > 0, before <= 0 || kbdTimedOut, sinceInput < 2 {
        kbdTimedOut = false
        hlog("keyboard backlight back on (typing, \(before) -> \(level), key \(String(format: "%.1f", sinceInput)) s ago)")
        return
    }
    if kbdTimedOut {
        kbdTimedOut = false
        if level == kbdLevelBeforeTimeout || kbdLevelBeforeTimeout < 0 {
            hlog("keyboard backlight back on (activity)")
            return
        }
    }
    // The kext stays quiet around sleep, so a change made then (the EC turns
    // the light off while asleep) never reaches us. The light coming back
    // afterwards then arrives as the same level we already had: not an F3 press.
    if level == before {
        hlog("keyboard backlight back to \(["off", "low", "high"][min(max(level, 0), 2)]) (after sleep)")
        return
    }
    hlog("keyboard backlight \(["off", "low", "high"][min(max(level, 0), 2)]) (\(before) -> \(level), key \(String(format: "%.1f", sinceInput)) s ago)")
    guard hudOn(),
          !justWoke() else { return }              // the EC restores the level after sleep
    kbdHUDShownAt = Date()
    KeyboardHUD.shared.show(level: level)
}

/// White in both modes: the glass is dimmed in both, so dark text would
/// disappear into it (the system indicator stays white in Light Mode too).
let hudInk = NSColor.white

final class LevelBar: NSView {
    var fraction: CGFloat = 0 { didSet { needsDisplay = true } }
    var steps = 3
    override func draw(_ dirtyRect: NSRect) {
        let barH: CGFloat = 4
        let bar = NSRect(x: 0, y: bounds.height - barH, width: bounds.width, height: barH)
        let r = barH / 2
        hudInk.withAlphaComponent(0.1).setFill()
        NSBezierPath(roundedRect: bar, xRadius: r, yRadius: r).fill()
        if fraction > 0 {
            var f = bar
            f.size.width = max(barH, bar.width * fraction)
            hudInk.setFill()
            NSBezierPath(roundedRect: f, xRadius: r, yRadius: r).fill()
        }
        // one dot per level (off, low, high) under the bar, like the volume indicator's steps
        hudInk.withAlphaComponent(0.35).setFill()
        let d: CGFloat = 2.5
        for i in 0..<steps {
            let x = (bar.width - d) * CGFloat(i) / CGFloat(max(steps - 1, 1))
            NSBezierPath(ovalIn: NSRect(x: x, y: 0, width: d, height: d)).fill()
        }
    }
}

/// A borderless panel that AppKit draws as if it were the active window.
/// Clear Liquid Glass is only clear in a window drawn as active; this one can
/// never become key (it would take your keystrokes), so without this the glass
/// falls back to plain frosting.
final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    func forceActiveAppearance() {
        // private AppKit call (macOS 26); skipped if it ever disappears
        let sel = NSSelectorFromString("_setForceMainAppearance:")
        guard responds(to: sel), let imp = method(for: sel) else { return }
        typealias SetBool = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(imp, to: SetBool.self)(self, sel, true)
    }
}

/// The on-screen indicator, in the place and style of macOS 26's own (top
/// right, Liquid Glass): a slider for the keyboard backlight (F3), or an icon
/// with a title and a state for mic mute (F7), airplane mode (F9) and
/// performance mode (Fn+P). Both use the same tuned glass.
final class HUD {
    static let shared = HUD()
    // the system volume indicator: 293 x 63 pt, corner radius about 25 pt
    private let size = NSSize(width: 293, height: 63)
    private let radius: CGFloat = 25
    /// Liquid Glass bends what lies just outside its edge into its rim, but it
    /// can only see as far as its own window: the window is this much larger
    /// than the glass on every side (it ignores the mouse, so it costs nothing).
    private let margin: CGFloat = 24
    /// How long it stays before fading (about the system indicator's time)
    static let holdSeconds = 4.0
    private var panel: HUDPanel?
    private var glassView: NSView?
    private var dimView: NSView?
    private var hide: DispatchWorkItem?

    // slider layout
    private let sliderGroup = NSView()
    let titleField = NSTextField(labelWithString: "Keyboard Brightness")
    private let bar = LevelBar()
    // status layout
    private let statusGroup = NSView()
    private let statusIcon = NSImageView()
    private let statusTitle = NSTextField(labelWithString: "")
    private let statusState = NSTextField(labelWithString: "")

    /// Explorer only: the glass's private "variant" (AppKit has more glass
    /// recipes than the two public styles; the system indicators use one of them).
    func setVariant(_ v: Int?) {
        guard let glass = glassView, let v else { return }
        let sel = NSSelectorFromString("set_variant:")
        guard glass.responds(to: sel), let imp = glass.method(for: sel) else {
            titleField.stringValue = "No private variants on this macOS"; return
        }
        typealias SetInt = @convention(c) (AnyObject, Selector, Int) -> Void
        unsafeBitCast(imp, to: SetInt.self)(glass, sel, v)
        titleField.stringValue = "Glass variant \(v)"
    }

    /// Slider ends. Right: the keyboard light glyph, bold ("high"). Left: the
    /// same glyph struck through ("off"), drawn here: SF Symbols has no light-off.
    private func sliderIcon(off: Bool, x: CGFloat) -> NSImageView {
        let v = NSImageView(frame: NSRect(x: x, y: 15, width: 20, height: 18))
        let cfg = NSImage.SymbolConfiguration(pointSize: off ? 11 : 13, weight: off ? .semibold : .bold)
        guard let full = NSImage(systemSymbolName: "light.max", accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg) else { return v }
        if off {
            let sz = NSSize(width: full.size.width, height: max(full.size.height, full.size.width * 0.8))
            let img = NSImage(size: sz, flipped: false) { rect in
                let glyph = NSRect(x: 0, y: (rect.height - full.size.height) / 2,
                                   width: full.size.width, height: full.size.height)
                full.draw(in: glyph)
                guard let ctx = NSGraphicsContext.current else { return true }
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: rect.minX + 1.5, y: rect.maxY - 1.5))
                slash.line(to: NSPoint(x: rect.maxX - 1.5, y: rect.minY + 1.5))
                slash.lineCapStyle = .round
                ctx.compositingOperation = .clear          // gap around the slash, as SF Symbols draw it
                slash.lineWidth = 4.4
                slash.stroke()
                ctx.compositingOperation = .sourceOver
                NSColor.black.setStroke()
                slash.lineWidth = 1.7
                slash.stroke()
                return true
            }
            img.isTemplate = true
            v.image = img
        } else {
            v.image = full
        }
        v.imageAlignment = .alignCenter
        v.imageScaling = .scaleProportionallyDown
        v.contentTintColor = hudInk
        return v
    }

    private func makePanel() -> HUDPanel {
        let outer = NSSize(width: size.width + 2 * margin, height: size.height + 2 * margin)
        let p = HUDPanel(contentRect: NSRect(origin: .zero, size: outer),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false                       // the system indicator has none
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let content = NSView(frame: NSRect(origin: .zero, size: size))

        // slider: title, off icon, bar, high icon
        sliderGroup.frame = content.bounds
        titleField.font = .systemFont(ofSize: 12, weight: .semibold)
        titleField.textColor = hudInk
        titleField.frame = NSRect(x: 16, y: 37, width: size.width - 32, height: 16)
        bar.frame = NSRect(x: 33, y: 13, width: size.width - 66, height: 13)
        sliderGroup.addSubview(titleField)
        sliderGroup.addSubview(sliderIcon(off: true, x: 9))
        sliderGroup.addSubview(bar)
        sliderGroup.addSubview(sliderIcon(off: false, x: size.width - 29))
        content.addSubview(sliderGroup)

        // status: icon, title, state
        statusGroup.frame = content.bounds
        statusIcon.frame = NSRect(x: 16, y: 14, width: 34, height: 34)
        statusIcon.imageAlignment = .alignCenter
        statusIcon.contentTintColor = hudInk
        statusTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        statusTitle.textColor = hudInk
        statusTitle.frame = NSRect(x: 60, y: 33, width: size.width - 76, height: 16)
        statusState.font = .systemFont(ofSize: 12)
        statusState.textColor = hudInk.withAlphaComponent(0.75)
        statusState.frame = NSRect(x: 60, y: 15, width: size.width - 76, height: 16)
        statusState.lineBreakMode = .byTruncatingTail
        [statusIcon, statusTitle, statusState].forEach { statusGroup.addSubview($0) }
        content.addSubview(statusGroup)

        let holder = NSView(frame: NSRect(origin: .zero, size: outer))   // transparent headroom
        let glassFrame = NSRect(x: margin, y: margin, width: size.width, height: size.height)
        if #available(macOS 26.0, *) {
            // Apple's recipe for clear Liquid Glass (HIG, Materials; SwiftUI
            // Glass.clear): a dimming layer *behind* the glass. With the private
            // glass variant 11 and the dimming tuned per appearance it matches
            // the system indicator. Tunable: hwsmc kbdhud dim|dimpos|variant.
            holder.wantsLayer = true
            let glass = NSGlassEffectView(frame: glassFrame)
            glass.style = defaults.string(forKey: "kbdHUDStyle") == "regular" ? .regular : .clear
            glass.cornerRadius = radius
            glassView = glass
            let over = defaults.string(forKey: "kbdHUDDimPos") == "over"
            let inset: CGFloat = over ? 2 : 0
            let dim = NSView(frame: glassFrame.insetBy(dx: inset, dy: inset))
            dim.wantsLayer = true
            dim.layer?.cornerRadius = radius - inset
            dim.layer?.cornerCurve = .continuous
            dimView = dim
            content.frame = glassFrame
            if over {
                holder.addSubview(glass)
                holder.addSubview(dim)
            } else {
                holder.addSubview(dim)
                holder.addSubview(glass)
            }
            holder.addSubview(content)
            p.contentView = holder
            p.forceActiveAppearance()
        } else {
            let blur = NSVisualEffectView(frame: content.frame)
            blur.material = .hudWindow
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = radius
            blur.layer?.masksToBounds = true
            blur.addSubview(content)
            blur.frame = glassFrame
            holder.addSubview(blur)
            p.contentView = holder
        }
        return p
    }

    /// Dimming behind the glass (black, alpha) per appearance.
    static let defaultDim: [String: Double] = ["dark": 0.30, "light": 0.15]   // tuned with variant 11
    static func dim(_ mode: String) -> Double {
        (defaults.object(forKey: "kbdHUDDim-\(mode)") as? Double) ?? defaultDim[mode] ?? 0
    }

    /// Keyboard backlight: slider with three levels.
    func show(level: Int, hold: Double = HUD.holdSeconds) {
        let p = prepare()
        sliderGroup.isHidden = false
        statusGroup.isHidden = true
        bar.fraction = CGFloat(min(max(level, 0), 2)) / 2
        present(p, hold: hold)
    }

    /// A key that switches something on or off.
    func showStatus(symbol: String, title: String, state: String, dimmedIcon: Bool = false,
                    hold: Double = HUD.holdSeconds) {
        let p = prepare()
        sliderGroup.isHidden = true
        statusGroup.isHidden = false
        let cfg = NSImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        statusIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        statusIcon.alphaValue = dimmedIcon ? 0.55 : 1
        statusTitle.stringValue = title
        statusState.stringValue = state
        present(p, hold: hold)
    }

    private func prepare() -> HUDPanel {
        let p = panel ?? makePanel()
        panel = p
        // Private glass variant 11 with Apple's dimming layer behind it matches
        // the system indicator (found with hwsmc kbdhud explore); -1 = none.
        let variant = (defaults.object(forKey: "kbdHUDVariant") as? Int) ?? 11
        if variant >= 0 { setVariant(variant); titleField.stringValue = "Keyboard Brightness" }
        // Follow the system appearance explicitly (the panel is drawn as active)
        let dark = isDarkMode()
        p.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        dimView?.layer?.backgroundColor = NSColor(white: 0, alpha: CGFloat(HUD.dim(dark ? "dark" : "light"))).cgColor
        return p
    }

    func hideNow() {
        hide?.cancel()
        hide = nil
        panel?.alphaValue = 0
        panel?.orderOut(nil)
    }

    private func present(_ p: HUDPanel, hold: Double) {
        // Top right of the screen with the menu bar, below it, like macOS 26's own
        if let screen = NSScreen.screens.first {
            let vf = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: vf.maxX - size.width - 10 - margin, y: vf.maxY - size.height - 8 - margin))
        }
        hide?.cancel()
        if !p.isVisible {
            p.alphaValue = 0
            p.orderFrontRegardless()
            p.forceActiveAppearance()
        }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        let work = DispatchWorkItem { [weak p] in
            guard let p else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; p.animator().alphaValue = 0 },
                                                 completionHandler: { if p.alphaValue == 0 { p.orderOut(nil) } })
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + hold, execute: work)
    }
}
typealias KeyboardHUD = HUD

// MARK: - Uninstall (asked for by the settings pane)

/// Runs uninstall.sh with an administrator password prompt. Started in its own
/// session, so it isn't stopped when the uninstaller stops this helper.
func runUninstaller() {
    let script = "/Library/Application Support/HuaweiSMC/uninstall.sh"
    guard FileManager.default.fileExists(atPath: script) else { hlog("uninstall: \(script) missing"); return }
    let apple = "do shell script \"/bin/bash '\(script)' --limit-off\" with prompt \"HuaweiSMC wants to remove its settings and helper.\" with administrator privileges"
    let argv = ["/usr/bin/osascript", "-e", apple]
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    posix_spawnattr_setflags(&attr, Int16(0x0400))            // POSIX_SPAWN_SETSID
    var cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) }
    cargs.append(nil)
    defer { cargs.forEach { free($0) } }
    var pid: pid_t = 0
    let r = posix_spawn(&pid, argv[0], nil, &attr, cargs, environ)
    hlog(r == 0 ? "uninstall: asking for the administrator password (pid \(pid))" : "uninstall: could not start osascript (\(r))")
}

/// The kext (0.4.3) keeps the limit in NVRAM and applies it from boot. The
/// helper keeps a copy as a fallback: if the kext came up without a limit but
/// one was set, it is sent again here, at login.
func restoreChargeLimit() {
    let kext = kextChargeLimit()
    let saved = defaults.integer(forKey: "chargeLimit")
    if kext >= 50 {
        defaults.set(kext, forKey: "chargeLimit")          // kext restored it itself: keep the copy in sync
    } else if saved >= 50 && saved <= 100 {
        setProp("HWSMC-ChargeLimit", saved)
        hlog("re-applied charge limit \(saved)% (NVRAM had none)")
    }
}

/// The limit was changed somewhere else (System Settings, CLI): follow it.
func syncChargeLimitFromKext() {
    let v = kextChargeLimit()
    defaults.set(v, forKey: "chargeLimit")
    hlog("charge limit is now \(v == 0 ? "off" : "\(v)%")")
}

var isDaemon = false

/// "Show on-screen indicators" (all of them: F3, F7, F9, Fn+P). Off: F3 shows
/// nothing, the others fall back to notifications. Saved here; the kext keeps a
/// copy (hud-enabled, kext 0.4.9) so the sandboxed settings pane can show and
/// change it.
func hudOn() -> Bool {
    if let v = defaults.object(forKey: "hudEnabled") as? Bool { return v }
    return defaults.object(forKey: "kbdHUD") as? Bool ?? true      // 1.0.12-1.0.23 setting
}
func setHUD(_ on: Bool, tellKext: Bool) {
    defaults.set(on, forKey: "hudEnabled")
    defaults.removeObject(forKey: "kbdHUD")
    defaults.synchronize()
    if tellKext { setProp("HWSMC-HUD", on ? 1 : 0) }
}

func runDaemon() -> Never {
    isDaemon = true
    // The LaunchAgent is shared by all users, so the log path is set here.
    let logDir = NSHomeDirectory() + "/Library/Logs"
    try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
    freopen(logDir + "/hwsmc.log", "a", stderr)
    hlog("hwsmc daemon \(HELPER_VERSION) starting")
    let app = NSApplication.shared
    // .accessory (not .prohibited): no Dock icon, never activates, but may show
    // the keyboard brightness indicator window
    app.setActivationPolicy(.accessory)
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                      object: nil, queue: .main) { _ in
        lastWake = Date()
        // backup: an indicator that popped up in the last moments was the
        // EC's wake flash, not you: take it away
        if Date().timeIntervalSince(kbdHUDShownAt) < 3 { HUD.shared.hideNow() }
        // the kext's quiet window ends 5 s after the wake: check once, just after
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { syncKbdLevelAfterWake() }
    }
    // an indicator shown right before sleep would freeze on screen (its timer
    // doesn't run asleep) and still be there after wake: hide it now
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
                                                      object: nil, queue: .main) { _ in
        HUD.shared.hideNow()
        noteKbdLevelAtSleep()
    }
    setupNotifications()
    watchDefaultInputChanges()
    watchMic()
    watchChargeHold()
    if !attachToKext() {
        // kext not up yet: retry every 5 s until it is (startup only)
        hlog("HuaweiSMC kext not found yet, retrying")
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler {
            if attachToKext() { t.cancel(); updateMicLED() }
        }
        t.resume()
        retainedTimer = t
    }
    app.run()
    exit(0)
}
// MARK: - CLI

func status() {
    refreshSnapshot()
    let svc = findService()
    guard svc != 0 else { print("HuaweiSMC kext not found"); exit(1) }
    defer { IOObjectRelease(svc) }
    let keys = ["build", "globe-mode", "fkeymode-macos", "fnlock-desired", "fnlock-state",
                "fnlock-sync-applied", "globe-sent", "kbd-backlight-level", "kbd-backlight-timeout",
                "mic-led", "charger-watts", "fan-left-rpm", "fan-right-rpm", "temperatures-c",
                "events-total", "event-last", "events-micmute", "events-airplane", "events-huaweikey",
                "events-slowcharger", "controls-applied",
                "wakes", "seconds-since-wake", "ec-direct", "ec-path", "ec-found-after-tries", "wake-notifier",
                "charge-start-pct", "charge-stop-pct", "charge-control", "charge-reapplied",
                "charge-to-full", "charge-to-full-status", "perf-mode", "fn-priority", "charge-limit-store", "helper-pid", "power", "fw-power-limits-w", "battery-details",
                "smc-keys", "smc-handler", "smc-submitted", "smc-submit-ret", "acpi-calls"]
    for k in keys {
        if let v = getProp(svc, k) { print("\(k): \(v)") }
    }
    print("mic muted (macOS): \(micIsMuted())")
    HWLog.summary(svc)
}

// MARK: - Shutdown and wake log (hwsmc log)
//
// Prints what the kext (0.6.0 or later) already published: the EC's own log
// of shutdowns and wakes, and its record of the last wakes. Asks for nothing,
// so it adds no work after a wake.

enum HWLog {
    static func num(_ d: [String: Any], _ k: String) -> Int? { (d[k] as? NSNumber)?.intValue }
    static func str(_ d: [String: Any], _ k: String) -> String? { d[k] as? String }

    static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM yyyy HH:mm:ss"
        return f
    }()

    static func date(_ d: [String: Any], _ k: String = "time") -> String? {
        num(d, k).map { dateFormat.string(from: Date(timeIntervalSince1970: TimeInterval($0))) }
    }

    /// EC times are rough (its clock runs slow), so no seconds and "about".
    static let roughFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM yyyy HH:mm"
        return f
    }()

    static func rough(_ d: [String: Any]) -> String {
        num(d, "time").map { "about " + roughFormat.string(from: Date(timeIntervalSince1970: TimeInterval($0))) } ?? "time unknown"
    }

    /// Only the codes whose meaning the records have shown.
    static func shutdownName(_ code: String) -> String {
        switch code {
        case "0x01": return "shut down (\(code))"
        case "0x03": return "went to sleep (\(code))"
        case "0x06": return "forced power-off (\(code))"
        default: return "shutdown, code \(code), meaning unknown"
        }
    }

    static func wakeName(_ code: String) -> String {
        switch code {
        case "0x01": return "started up (\(code))"
        case "0x03": return "woken by the power button (\(code))"
        case "0x04": return "woken by USB or a timer (\(code))"
        case "0x20": return "woken by opening the lid (\(code))"
        default: return "wake, code \(code), meaning unknown"
        }
    }

    static func duration(_ s: Int) -> String {
        if s < 120 { return "\(s) s" }
        if s < 7200 { return "\(s / 60) min \(s % 60) s" }
        return "\(s / 3600) h \(s / 60 % 60) min"
    }

    static func entry(_ e: [String: Any]) -> String {
        if let err = str(e, "error") { return err }
        var parts: [String] = []
        if let s = str(e, "shutdown-code") { parts.append(shutdownName(s)) }
        if let w = str(e, "wake-code") { parts.append(wakeName(w)) }
        if parts.isEmpty { parts.append("no code") }
        if let x = str(e, "extra"), x != "0x00" { parts.append("extra value \(x)") }
        return parts.joined(separator: ", ")
    }

    static func line(_ k: String, _ v: String) -> String {
        "      " + k.padding(toLength: 18, withPad: " ", startingAt: 0) + v
    }

    /// How the last session ended, and what macOS was told about it (kext 0.7.1).
    static func lastShutdown(_ svc: io_service_t) -> [String: Any]? { getProp(svc, "last-shutdown") as? [String: Any] }

    static func causeText(_ d: [String: Any]) -> String {
        (str(d, "cause") ?? "?") + (str(d, "ec-code").map { " (\($0))" } ?? "")
    }

    static func toldText(_ d: [String: Any]) -> String {
        guard let v = num(d, "macos-told") else { return "macOS hasn't asked yet" }
        if let c = num(d, "macos-corrected") { return "first told \(v), corrected to \(c) (forced)" }
        return "macOS was told \(v)" + (v == 5 ? " (normal)" : v == 3 ? " (forced)" : "")
    }

    static func shutdownText(_ svc: io_service_t) -> [String] {
        guard let d = lastShutdown(svc) else { return [] }
        var out = ["How the last session ended", line("cause", causeText(d)), line("macOS", toldText(d))]
        func sec(_ k: String) -> String? { num(d, k).map { String(format: "%.2f s", Double($0) / 1000) } }
        if let e = sec("ec-read-ms") {
            let asked = sec("macos-asked-ms").map { "macOS asked at \($0)" } ?? "macOS hasn't asked yet"
            out.append(line("time since start", "the EC answered at \(e), \(asked)"))
        }
        return out + [""]
    }

    static func ecText(_ svc: io_service_t) -> [String] {
        var out = ["EC log: shutdowns and wakes, as the laptop's own controller recorded them"]
        let status = getProp(svc, "ec-log-status") as? String ?? "?"
        let count = (getProp(svc, "ec-log-count") as? NSNumber)?.intValue
        out.append("   " + (count.map { "\($0) entries, " } ?? "") + status)
        out.append("   Times are rough: this controller's clock runs slow until the next startup.")
        for e in getProp(svc, "ec-log") as? [[String: Any]] ?? [] {
            let n = "#\(num(e, "number") ?? 0)".padding(toLength: 6, withPad: " ", startingAt: 0)
            out.append("   " + n + rough(e).padding(toLength: 26, withPad: " ", startingAt: 0) + entry(e))
        }
        let codes = getProp(svc, "ec-boot-codes") as? [[String: Any]] ?? []
        if !codes.isEmpty {
            out.append("")
            out.append("Huawei's boot codes, read when macOS started")
            for c in codes {
                let which = (str(c, "which") ?? "?").padding(toLength: 10, withPad: " ", startingAt: 0)
                out.append("   " + which + rough(c) + "   code \(str(c, "code") ?? "?")")
            }
        }
        return out
    }

    /// The reason macOS found by itself for a wake the kext left alone, e.g. RTC.
    static func macOSReason(_ w: [String: Any]) -> String? {
        guard str(w, "cause") == "unclear", let r = str(w, "macos-reason-later"),
              !r.isEmpty, r != "not set", r != "empty" else { return nil }
        return r
    }

    static func wakeCause(_ w: [String: Any]) -> String {
        guard let r = macOSReason(w) else { return str(w, "cause") ?? "?" }
        return r.hasPrefix("RTC") ? "scheduled by macOS (\(r))" : "named by macOS (\(r))"
    }

    static func wakeText(_ w: [String: Any]) -> [String] {
        var out = ["   #\(num(w, "number") ?? 0)  \(date(w) ?? "?"), asleep \(duration(num(w, "asleep-s") ?? 0)): \(wakeCause(w))"]
        var screen = str(w, "screen") ?? "?"
        if screen == "turned on", let ms = num(w, "decided-ms") {
            screen += String(format: ", %.1f s after the kext noticed the wake", Double(ms) / 1000)
        }
        out.append(line("screen", screen))
        out.append(line("name for macOS", macOSReason(w) != nil ? "not needed, macOS has its own" : str(w, "name") ?? "?"))
        if let t = str(w, "macos-type-later") {
            out.append(line("macOS 5 s later", "type \(t), reason \(str(w, "macos-reason-later") ?? "?")"))
        }
        out.append(line("EC code", str(w, "ec-code") ?? "?"))
        out.append(line("XHC0 woke it", str(w, "usb-xhc0") ?? "?"))
        out.append(line("XHC1 woke it", str(w, "usb-xhc1") ?? "?"))
        out.append(line("on XHC1 at sleep", str(w, "xhc1-devices") ?? "?"))
        out.append(line("lid", str(w, "lid") ?? "?"))
        if let ec = w["ec-log-new"] as? [[String: Any]] {
            if ec.isEmpty { out.append(line("EC log", "nothing new")) }
            for e in ec { out.append(line("EC log #\(num(e, "number") ?? 0)", entry(e))) }
        } else {
            out.append(line("EC log", "not read for this wake"))
        }
        return out
    }

    static func service() -> io_service_t {
        let svc = findService()
        guard svc != 0 else { print("HuaweiSMC kext not found"); exit(1) }
        return svc
    }

    static func run() -> Never {
        let svc = service()
        let wakes = getProp(svc, "wake-record") as? [[String: Any]] ?? []
        guard getProp(svc, "ec-log-status") != nil, wakes.isEmpty || wakes[0]["cause"] != nil else {
            print("This needs HuaweiSMC kext 0.7.0 or later (loaded: \(getProp(svc, "build") as? String ?? "?")).")
            exit(1)
        }
        var out = shutdownText(svc) + ecText(svc)
        out.append("")
        out.append("Wakes since macOS started, newest first (macOS's own time)")
        if wakes.isEmpty { out.append("   none yet (or WakeRecord is off in the kext's Info.plist)") }
        for w in wakes { out += wakeText(w); out.append("") }
        print(out.joined(separator: "\n"))
        exit(0)
    }

    /// Two lines for hwsmc status.
    static func summary(_ svc: io_service_t) {
        guard let status = getProp(svc, "ec-log-status") as? String else { return }
        let log = getProp(svc, "ec-log") as? [[String: Any]] ?? []
        print("EC log: \(status)" + (log.first.map { "; newest: \(entry($0)), \(rough($0))" } ?? ""))
        if let d = lastShutdown(svc) { print("last session ended: \(causeText(d)); \(toldText(d))") }
        let wakes = getProp(svc, "wake-record") as? [[String: Any]] ?? []
        if let w = wakes.first {
            print("last wake: \(date(w) ?? "?"), \(wakeCause(w)), screen \(str(w, "screen") ?? "?") (details: hwsmc log)")
        }
    }
}

// MARK: - CPU monitor (hwsmc cpu)
//
// Reads only while it runs: once, or every second with --watch. Everything
// comes from the AMD kext's read selectors (no root needed), the PM table
// snapshot the kext keeps while someone asks for it, hwsmc-cpud's published
// state and the battery. Nothing here writes.

enum CPUMon {
    static var conn: io_connect_t = 0
    static var prevTicks: [[UInt32]] = []

    static func open() -> Bool {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AMDRyzenCPUPowerManagement"))
        guard svc != 0 else { return false }
        defer { IOObjectRelease(svc) }
        return IOServiceOpen(svc, mach_task_self_, 0, &conn) == KERN_SUCCESS
    }

    /// Scalars in, scalars and bytes out; nil on failure.
    static func call(_ sel: UInt32, _ input: [UInt64] = [], scalars: Int = 0, bytes: Int = 0) -> ([UInt64], [UInt8])? {
        var inp = input
        var out = [UInt64](repeating: 0, count: max(scalars, 1))
        var n = UInt32(scalars)
        var buf = [UInt8](repeating: 0, count: max(bytes, 1))
        var size = bytes
        let r = IOConnectCallMethod(conn, sel, &inp, UInt32(inp.count), nil, 0, &out, &n, &buf, &size)
        guard r == KERN_SUCCESS else { return nil }
        return (Array(out.prefix(Int(n))), Array(buf.prefix(size)))
    }

    static func f32(_ b: [UInt8], _ i: Int) -> Float {
        guard b.count >= (i + 1) * 4 else { return .nan }
        var bits: UInt32 = 0
        for k in 0..<4 { bits |= UInt32(b[i * 4 + k]) << (8 * UInt32(k)) }
        return Float(bitPattern: bits)
    }

    static func u64(_ b: [UInt8], _ i: Int) -> UInt64 {
        guard b.count >= (i + 1) * 8 else { return 0 }
        var v: UInt64 = 0
        for k in 0..<8 { v |= UInt64(b[i * 8 + k]) << (8 * UInt64(k)) }
        return v
    }

    /// Per logical CPU load (0...100) since the last call.
    static func loads() -> [Double] {
        var count: natural_t = 0
        var arr: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &arr, &infoCount) == KERN_SUCCESS,
              let a = arr else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: a), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.size)) }
        let n = Int(count)
        var now: [[UInt32]] = []
        for i in 0..<n {
            let base = i * Int(CPU_STATE_MAX)
            now.append([UInt32(bitPattern: a[base + Int(CPU_STATE_USER)]), UInt32(bitPattern: a[base + Int(CPU_STATE_SYSTEM)]),
                        UInt32(bitPattern: a[base + Int(CPU_STATE_IDLE)]), UInt32(bitPattern: a[base + Int(CPU_STATE_NICE)])])
        }
        defer { prevTicks = now }
        guard prevTicks.count == n else { return [] }
        return (0..<n).map { i in
            let d = (0..<4).map { Double(now[i][$0] &- prevTicks[i][$0]) }
            let total = d.reduce(0, +)
            return total > 0 ? (d[0] + d[1] + d[3]) * 100 / total : 0
        }
    }

    /// Battery draw in W while on battery (from AppleSmartBattery), else nil.
    static func batteryDrawW() -> Double? {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        guard (getProp(svc, "ExternalConnected") as? Bool) != true,
              let mA = (getProp(svc, "InstantAmperage") ?? getProp(svc, "Amperage")) as? NSNumber,
              let mV = getProp(svc, "Voltage") as? NSNumber else { return nil }
        var a = mA.int64Value                  // a negative value can come as its 64-bit pattern
        if a > 32_767 && a < 65_536 { a -= 65_536 }   // ...or as a 16-bit one
        let w = abs(Double(a)) * mV.doubleValue / 1_000_000
        return w > 0 ? w : nil
    }

    /// The PM table head (Renoir/Cezanne layouts only), with its age in ms.
    static func pmHead() -> (f: [Float], ageMs: UInt64, version: UInt64)? {
        guard case let (i, _)? = call(56, scalars: 8), i.count >= 7, i[5] == 1, i[2] >= 0x48 else { return nil }
        let family = (i[0] >> 16) & 0xFF
        guard family == 0x37 || family == 0x40,
              case let (_, b)? = call(57, [1, 0], bytes: 0x48), b.count >= 0x48 else { return nil }
        return ((0..<18).map { f32(b, $0) }, i[6], i[0])
    }

    static func status() -> [String: Any]? {
        let svc = findService()
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        guard let s = getProp(svc, "cpu-status") as? String, let d = s.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }

    static func w(_ v: Float) -> String { v.isFinite && v >= 0 && v < 500 ? String(format: "%5.1f W", v) : "    –  " }

    static func frame() -> String {
        var out: [String] = []
        func line(_ k: String, _ v: String) { out.append(k.padding(toLength: 24, withPad: " ", startingAt: 0) + v) }

        // package
        if case let (sc, m)? = call(4, scalars: 1, bytes: 67 * 4), let cores = sc.first {
            line("Package power", w(f32(m, 0)) + "   (the kext's estimate)")
            line("Package temperature", String(format: "%5.1f °C", f32(m, 1)))
            let clocks: [Int] = (0..<Int(min(cores, 64))).map { i in
                let v = f32(m, 3 + i)
                return v.isFinite && v >= 0 && v < 10_000 ? Int(v.rounded()) : 0
            }
            if !clocks.isEmpty {
                line("Core clocks (MHz)", clocks.map { String($0) }.joined(separator: " "))
            }
        }
        let l = loads()
        if !l.isEmpty {
            line("CPU load", String(format: "%.0f %% average, busiest thread %.0f %%", l.reduce(0, +) / Double(l.count), l.max() ?? 0))
        }
        if let b = batteryDrawW() { line("Battery draw", String(format: "%5.1f W   (whole laptop)", b)) }

        // firmware limits
        out.append("")
        if let pm = pmHead() {
            let f = pm.f
            let old = pm.ageMs > 3000 ? "  (old: the kext hasn't refreshed it)" : ""
            line("Firmware (PM table)", String(format: "version %06llX, %.1f s old", pm.version, Double(pm.ageMs) / 1000) + old)
            line("  STAPM", "\(w(f[1])) of \(w(f[0]))   long average")
            line("  Slow", "\(w(f[5])) of \(w(f[4]))   short average")
            line("  Fast", "\(w(f[3])) of \(w(f[2]))   now")
            if f[16].isFinite, f[17].isFinite, f[16] > 0, f[16] < 150 {
                line("  Temperature", String(format: "%5.1f of %.0f °C", f[17], f[16]))
            }
        } else {
            line("Firmware (PM table)", "not available")
        }

        // settings in force
        out.append("")
        if case let (e, _)? = call(23, scalars: 2), e.count >= 2 {
            line("EPP", e[0] == 1 ? "\(e[1])/255" : "CPPC off (EPP not used)")
        }
        if case let (_, b)? = call(11, bytes: 16), u64(b, 0) != 0 { line("Boost (CPB)", u64(b, 1) != 0 ? "on" : "off") }
        if case let (s, _)? = call(34, scalars: 6), s.count >= 3 { line("Deep idle (CC6)", s[2] == 1 ? "on" : "off") }
        let st = status()
        let check = st?["check"] as? [String: Any]
        if case let (p, _)? = call(36, scalars: 3), let mw = p.first, mw > 0 {
            let live = st?["live"] as? [String: Any]
            if let pct = live?["firmwarePercent"] as? Int {
                line("Power limit (kext)", "\((mw + 500) / 1000) W sent: the firmware holds fast and slow at \(pct) % after sleep")
            } else {
                line("Power limit (kext)", "\((mw + 500) / 1000) W")
            }
        }
        if case let (r, _)? = call(68, scalars: 8), r.count >= 8, r[3] > 0,
           case let (_, c)? = call(1, bytes: 32) {
            let base = Double(f32(c, 0))
            let mhz = { (perf: UInt64) -> Int in Int((Double(perf) * base / Double(r[3])).rounded()) }
            if r[6] != 0 && r[6] < r[4] {
                line("Clock cap", "≤ \(mhz(r[6])) MHz (max perf \(r[6]) of \(r[4]))")
            } else {
                line("Clock cap", "none")
            }
        }

        // hwsmc-cpud
        out.append("")
        if let st = st {
            let sel = st["selection"] as? [String: Any]
            line("Profile", (sel?["name"] as? String) ?? "none")
            if let h = st["held"] as? String {
                line("Held", h == "lowPowerMode" ? "Low Power Mode is on" : "Performance Mode is on")
            }
            let enabled = (st["idleLimitsEnabled"] as? Bool) ?? true
            line("Idle clock limits", enabled
                 ? "on: idle under \((st["idleThreshold"] as? Int) ?? 8) %, busy over \((st["loadThreshold"] as? Int) ?? 85) %"
                 : "off")
            if let c = check {
                let bad = (c["mismatches"] as? [String]) ?? []
                let ok = (c["confirmed"] as? [String]) ?? []
                let heat = c["eppHeldAtC"] as? Int
                if bad.isEmpty && !ok.isEmpty { line("Last apply", "confirmed by the CPU (\(ok.joined(separator: ", ")))") }
                if let t = heat, let e = c["eppWaiting"] as? Int {
                    line("EPP held by heat", "\(t) °C at the last check; \(e) comes back once it cools below 85 °C")
                }
                for m in bad { line("Last apply", "MISMATCH: \(m)") }
            }
            if let f = st["failures"] as? [String], !f.isEmpty { line("Failures", f.joined(separator: "; ")) }
        } else {
            line("CPU tuning service", "no state published")
        }
        return out.joined(separator: "\n")
    }

    static func run(_ args: [String]) -> Never {
        guard open() else {
            print("AMDRyzenCPUPowerManagement isn't loaded (or couldn't be opened).")
            exit(1)
        }
        let watch = args.contains("--watch") || args.contains("-w")
        // The kext samples only while someone asks: ask once, give it a
        // second, then read (the PM table is kept fresh the same way).
        _ = call(4, scalars: 1, bytes: 67 * 4)
        _ = call(56, scalars: 8)
        _ = loads()
        Thread.sleep(forTimeInterval: 1.1)
        // wait (up to about 3 s more) for a PM table the kext captured just now
        for _ in 0..<12 {
            // no table size: this CPU has none; not valid yet: the first capture is on its way
            guard case let (i, _)? = call(56, scalars: 8), i.count >= 7, i[2] > 0 else { break }
            if i[5] == 1 && i[6] < 1500 { break }
            Thread.sleep(forTimeInterval: 0.25)
        }
        if !watch {
            print(frame())
            exit(0)
        }
        signal(SIGINT) { _ in print("\u{1B}[?25h"); exit(0) }
        signal(SIGTERM) { _ in print("\u{1B}[?25h"); exit(0) }
        print("\u{1B}[?25l", terminator: "")
        while true {
            let f = frame()
            print("\u{1B}[H\u{1B}[2J" + f + "\n\nEvery second · Ctrl-C to stop")
            fflush(stdout)
            Thread.sleep(forTimeInterval: 1)
        }
    }
}

func usage() -> Never {
    print("""
    usage: hwsmc status
           hwsmc kbdtimeout 0|5|10|15|30|60|300
           hwsmc micled 0|1
           hwsmc chargelimit off|50..100
           hwsmc chargefull [cancel]  charge to 100% once, then the limit again
           hwsmc hud on|off|status    on-screen indicators for F3, F7, F9 and Fn+P
           hwsmc chime on|off|status|test   charging sound when power is connected
           hwsmc check                guided sanity check of the kext, helper and pane
           hwsmc kbdhud test          show every indicator once
           hwsmc kbdhud clear|regular glass style of the indicator (default clear)
           hwsmc kbdhud dim dark|light 0..0.6   dimming layer opacity (default dark 0.30, light 0.15)
           hwsmc kbdhud dimpos under|over       dimming layer behind the glass (Apple's way) or on it
           hwsmc kbdhud explore [from] [to]     cycle the glass's private variants (default 0..23)
           hwsmc kbdhud variant N|off|default   private glass variant (default 11, off = public glass)
           hwsmc perf on|off|status
           hwsmc cpu [--watch]        CPU power draw, firmware limits, clocks and tuning state (reads only)
           hwsmc fnpriority functions|hotkeys|status
           hwsmc log                  shutdowns and wakes from the EC's log, and the last 8 wakes in detail
           hwsmc ecdump
           hwsmc settings          open the HuaweiSMC pane in System Settings
           hwsmc version
           hwsmc mic
           hwsmc airplane
           hwsmc daemon
    """)
    exit(2)
}

let args = CommandLine.arguments
guard args.count >= 2 else { usage() }
switch args[1] {
case "daemon":
    runDaemon()
case "status":
    status()
case "kbdtimeout":
    guard args.count == 3, let v = Int(args[2]), [0, 5, 10, 15, 30, 60, 300].contains(v) else { usage() }
    exit(setProp("HWSMC-KbdTimeout", v) ? 0 : 1)
case "micled":
    guard args.count == 3, let v = Int(args[2]), (0...1).contains(v) else { usage() }
    exit(setProp("HWSMC-MicLED", v) ? 0 : 1)
case "chargelimit":
    guard args.count == 3 else { usage() }
    let v: Int
    if args[2] == "off" { v = 0 }
    else if let n = Int(args[2]), (50...100).contains(n) { v = n }
    else { usage() }
    defaults.set(v, forKey: "chargeLimit")
    defaults.synchronize()
    if setProp("HWSMC-ChargeLimit", v) {
        if v == 0 {
            print("Charge control off. macOS manages the charge limit again (applies from its next write, at the latest after a reboot).")
        } else {
            print("Charge limit \(v == 100 ? "100% (Huawei fixed-full: 95/100)" : "\(v)% (starts charging below \(v - 5)%)").")
            print("Warning: while this is on, macOS's own charge limit setting is ignored.")
        }
        let svc = findService()
        if svc != 0 {
            if let store = getProp(svc, "charge-limit-store") as? String { print("Stored: \(store)") }
            IOObjectRelease(svc)
        }
        exit(0)
    }
    exit(1)
case "chargefull":
    let cancel = args.count == 3 && args[2] == "cancel"
    guard args.count == 2 || cancel else { usage() }
    if !cancel && kextChargeLimit() == 0 { print("No custom charge limit is on, so the battery already charges to full."); exit(1) }
    exit(setProp("HWSMC-ChargeToFull", cancel ? 0 : 1) ? 0 : 1)
case "kbdhud":
    guard args.count >= 3 else { usage() }
    switch args[2] {
    case "dimpos":
        guard args.count == 4, ["under", "over"].contains(args[3]) else { usage() }
        defaults.set(args[3], forKey: "kbdHUDDimPos")
        defaults.synchronize()
        print("Dimming layer \(args[3]) the glass. Try it with: hwsmc kbdhud test")
        exit(0)
    case "dim":
        // hwsmc kbdhud dim dark|light 0..0.6
        guard args.count == 5, ["dark", "light"].contains(args[3]), let a = Double(args[4]), (0...0.6).contains(a)
        else { usage() }
        defaults.set(a, forKey: "kbdHUDDim-\(args[3])")
        defaults.synchronize()
        print("\(args[3].capitalized) Mode dimming \(a). Try it with: hwsmc kbdhud test")
        exit(0)
    case "clear", "regular":
        defaults.set(args[2], forKey: "kbdHUDStyle")
        defaults.synchronize()
        print("Glass style \(args[2]). The helper uses it from its next start (or try it now with: hwsmc kbdhud test).")
        exit(0)
    case "on", "off":                          // older name of hwsmc hud on|off
        setHUD(args[2] == "on", tellKext: true)
        print("On-screen indicators \(args[2]).")
        exit(0)
    case "explore":
        // hwsmc kbdhud explore [from] [to]: clear glass, no dimming, one private
        // variant every 3 s, its number in the title. Note the ones that look
        // like the system's Display indicator.
        let from = args.count >= 4 ? Int(args[3]) ?? 0 : 0
        let to = args.count >= 5 ? Int(args[4]) ?? 23 : 23
        defaults.set("clear", forKey: "kbdHUDStyle")
        defaults.set("under", forKey: "kbdHUDDimPos")
        defaults.set(0.0, forKey: "kbdHUDDim-dark")
        defaults.set(0.0, forKey: "kbdHUDDim-light")
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let list = Array(min(from, to)...max(from, to))
        for (i, v) in list.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 3.0) {
                KeyboardHUD.shared.show(level: 1, hold: 2.9)
                KeyboardHUD.shared.setVariant(v)
                print("variant \(v)")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(list.count) * 3.0 + 0.5) { exit(0) }
        app.run()
    case "variant":
        // hwsmc kbdhud variant N|off: use a private variant for the real indicator
        guard args.count == 4 else { usage() }
        if args[3] == "off" { defaults.set(-1, forKey: "kbdHUDVariant") }
        else if args[3] == "default" { defaults.removeObject(forKey: "kbdHUDVariant") }
        else if let v = Int(args[3]) { defaults.set(v, forKey: "kbdHUDVariant") } else { usage() }
        defaults.synchronize()
        print("Saved. The helper uses it from its next start; hwsmc kbdhud test shows it now.")
        exit(0)
    case "test":
        // shows the three levels in this process (the helper shows it on F3)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        // the three backlight levels, then the three key indicators
        let steps: [() -> Void] = [
            { HUD.shared.show(level: 2, hold: 1.4) }, { HUD.shared.show(level: 1, hold: 1.4) },
            { HUD.shared.show(level: 0, hold: 1.4) },
            { HUD.shared.showStatus(symbol: "mic.slash.fill", title: "Microphone", state: "Muted", hold: 1.4) },
            { HUD.shared.showStatus(symbol: "airplane", title: "Airplane Mode", state: "On", hold: 1.4) },
            { HUD.shared.showStatus(symbol: "gauge.with.dots.needle.67percent", title: "Performance Mode", state: "On") }
        ]
        for (i, step) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.5, execute: step)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(steps.count - 1) * 1.5 + HUD.holdSeconds + 0.5) { exit(0) }
        app.run()
    default: usage()
    }
case "chime":
    // charging sound when power is connected (also in the settings pane)
    guard args.count == 3, ["on", "off", "status", "test"].contains(args[2]) else { usage() }
    switch args[2] {
    case "status": print(chimeOn() ? "on" : "off")
    case "test":
        playChime()
        Thread.sleep(forTimeInterval: 2)
    default:
        setChime(args[2] == "on", tellKext: true)
        print("Charging sound \(args[2]).")
    }
    exit(0)
case "check":
    // the guided sanity check (installed with the helper)
    let script = "/Library/Application Support/HuaweiSMC/hwsmc-check.sh"
    guard FileManager.default.fileExists(atPath: script) else { print("Not installed: \(script)"); exit(1) }
    let argv = ["/bin/bash", script] + Array(args.dropFirst(2))
    var cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) }
    cargs.append(nil)
    execv("/bin/bash", &cargs)                 // replaces this process; returns only on failure
    print("Could not start the check script.")
    exit(1)
case "hud":
    // master switch for all on-screen indicators (also in the settings pane)
    guard args.count == 3, ["on", "off", "status"].contains(args[2]) else { usage() }
    if args[2] == "status" { print(hudOn() ? "on" : "off"); exit(0) }
    setHUD(args[2] == "on", tellKext: true)
    print("On-screen indicators \(args[2])." + (args[2] == "off" ? " F7, F9 and Fn+P use notifications instead; F3 shows nothing." : ""))
    exit(0)
case "perf":
    guard args.count == 3 else { usage() }
    switch args[2] {
    case "on":
        if let pct = batteryPercent(), pct < PERF_MIN_BATTERY {
            print("Battery is at \(pct)%. Performance mode needs at least \(PERF_MIN_BATTERY)%.")
            exit(1)
        }
        exit(setProp("HWSMC-Perf", 1) ? 0 : 1)
    case "off": exit(setProp("HWSMC-Perf", 0) ? 0 : 1)
    case "status":
        let svc = findService()
        guard svc != 0 else { print("HuaweiSMC kext not found"); exit(1) }
        let v = (getProp(svc, "perf-mode") as? NSNumber)?.intValue ?? -1
        IOObjectRelease(svc)
        print(v == 1 ? "performance (up to 54 W on AC)" : v == 0 ? "balanced (up to 45 W)" : "unknown")
    default: usage()
    }
case "log":
    HWLog.run()
case "ecdump":
    // Read-only dump of all 256 EC registers (for finding unknown values).
    guard setProp("HWSMC-ECDump", 1) else { exit(1) }
    let svc = findService()
    guard svc != 0, let raw = getProp(svc, "ec-dump") as? Data, raw.count == 256 else { print("no dump"); exit(1) }
    let d = [UInt8](raw)
    IOObjectRelease(svc)
    print("     " + (0..<16).map { String(format: "%02X", $0) }.joined(separator: " "))
    for row in 0..<16 {
        let bytes = (0..<16).map { String(format: "%02X", d[row * 16 + $0]) }.joined(separator: " ")
        print(String(format: "%02X:  ", row * 16) + bytes)
    }
case "fnpriority":
    // PC Manager's "Prioritise functions / hotkeys". Stored in the EC, so it
    // also applies in Windows (PC Manager reads it back).
    guard args.count == 3 else { usage() }
    switch args[2] {
    case "functions": exit(setProp("HWSMC-FnPriority", 1) ? 0 : 1)
    case "hotkeys":   exit(setProp("HWSMC-FnPriority", 0) ? 0 : 1)
    case "status":
        refreshSnapshot()
        let svc = findService()
        guard svc != 0 else { print("HuaweiSMC kext not found"); exit(1) }
        print((getProp(svc, "fn-priority") as? String) ?? "unknown")
        IOObjectRelease(svc)
    default: usage()
    }
case "settings":
    if !openSettingsPane() { print("The HuaweiSMC settings pane isn't installed."); exit(1) }
case "cpu":
    CPUMon.run(Array(args.dropFirst(2)))
case "version":
    print("hwsmc \(HELPER_VERSION)")
case "mic":
    toggleMic()
case "airplane":
    toggleAirplane()
default:
    usage()
}
