// HuaweiSMC settings pane: data model.
//
// Reads the HuaweiSMC kext (HuaweiSMCWMI), the VirtualSMC fork's charge-limit
// state (SMCBatteryManager), AppleSmartBattery and macOS's power sources, and
// sends settings to the kext the same way `hwsmc` does (IORegistry properties).
// It refreshes every 2 s while the pane is visible and stops when it isn't.

import Foundation
import AppKit
import IOKit
import IOKit.ps

let PANE_VERSION = "1.1.11"

final class PaneModel: NSObject, ObservableObject {

    @Published private(set) var kext: [String: Any]?
    @Published private(set) var battery: [String: Any]?          // AppleSmartBattery
    @Published private(set) var macOSLimit: [String: Any]?       // SMCBatteryManager "ChargeLimit"
    @Published private(set) var percent: Int?
    @Published private(set) var onAC = false
    @Published private(set) var isCharging = false
    @Published private(set) var isCharged = false
    @Published var lastError: String?

    private var timer: Timer?
    private var ticks = 0

    // MARK: Lifecycle

    func start() {
        refresh(details: true)
        guard timer == nil else { return }
        let t = Timer(timeInterval: 2, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func tick() {
        ticks += 1
        refresh(details: ticks % 30 == 0)      // battery details once a minute, EC values every 2 s
    }

    func refresh(details: Bool) {
        _ = send("HWSMC-Refresh", details ? 2 : 1, quiet: true)
        kext = Self.properties(of: "HuaweiSMCWMI")
        readCPUStatus()
        battery = Self.properties(of: "AppleSmartBattery")
        // kext 0.4.5 passes the fork's state on: this sandboxed pane can't read the fork itself
        macOSLimit = (kext?["macos-charge-limit"] as? [String: Any])
            ?? (Self.properties(of: "SMCBatteryManager")?["ChargeLimit"] as? [String: Any])
        readPowerSources()
    }

    // MARK: IORegistry

    private static func service(_ cls: String) -> io_service_t {
        IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(cls))
    }

    static func properties(of cls: String) -> [String: Any]? {
        let svc = service(cls)
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = props?.takeRetainedValue() as? [String: Any] else { return nil }
        return d
    }

    /// Sends a setting to the kext. Returns false (and sets lastError) if it failed.
    @discardableResult
    func send(_ key: String, _ value: Int, quiet: Bool = false) -> Bool {
        let svc = Self.service("HuaweiSMCWMI")
        guard svc != 0 else {
            if !quiet { lastError = "The HuaweiSMC kext isn't loaded." }
            return false
        }
        defer { IOObjectRelease(svc) }
        let r = IORegistryEntrySetCFProperty(svc, key as CFString, NSNumber(value: value))
        if r != KERN_SUCCESS && !quiet {
            lastError = String(format: "The kext refused this setting (0x%08x).", UInt32(bitPattern: r))
        }
        return r == KERN_SUCCESS
    }

    private func readPowerSources() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return }
        if let src = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
            onAC = (src as String) == kIOPSACPowerValue
        }
        guard let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            if let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 {
                percent = cur * 100 / max
            }
            isCharging = (d[kIOPSIsChargingKey] as? Bool) ?? false
            isCharged = (d[kIOPSIsChargedKey] as? Bool) ?? false
        }
    }

    // MARK: Values

    private func num(_ k: String, in d: [String: Any]?) -> Int? { (d?[k] as? NSNumber)?.intValue }
    func k(_ key: String) -> Int? { num(key, in: kext) }

    var kextLoaded: Bool { kext != nil }
    var kextVersion: String { kext?["build"] as? String ?? "–" }

    var temperatures: [String: Int] {
        var out: [String: Int] = [:]
        (kext?["temperatures-c"] as? [String: Any])?.forEach { out[$0.key] = ($0.value as? NSNumber)?.intValue }
        return out
    }

    var power: [String: Any]? { kext?["power"] as? [String: Any] }
    var details: [String: Any]? { kext?["battery-details"] as? [String: Any] }
    var limits: [String: Any]? { kext?["fw-power-limits-w"] as? [String: Any] }

    var chargerPort: String? {
        let p = power?["charger-port"] as? String
        return (p == nil || p == "none") ? nil : p
    }
    var chargerWatts: Int? { k("charger-watts").flatMap { $0 > 0 ? $0 : nil } }

    /// Whole-system draw while on battery (W).
    var batteryDrawWatts: Double? {
        guard let mw = num("battery-mw", in: power), mw < 0 else { return nil }
        return Double(-mw) / 1000
    }

    var perfOn: Bool { k("perf-mode") == 1 }
    var perfAllowed: Bool { onAC && (percent ?? 100) >= 20 }

    var fnHotkeys: Bool { (kext?["fn-priority"] as? String) == "hotkeys" }
    var backlightTimeout: Int { k("kbd-backlight-timeout") ?? 30 }

    var customLimit: Int { k("charge-control") ?? 0 }
    var limitStore: String { kext?["charge-limit-store"] as? String ?? "" }
    /// kext 0.4.7: "Charge to Full Now" (and requests to the helper)
    var fullChargeSupported: Bool { kext?["charge-to-full"] != nil }
    /// kext 0.4.9: the helper's "show on-screen indicators" setting
    var hudSupported: Bool { kext?["hud-enabled"] != nil }
    var hudEnabled: Bool { k("hud-enabled") != 0 }
    /// kext 0.4.10: the helper's charging sound setting
    var chimeSupported: Bool { kext?["chime-enabled"] != nil }
    var chimeEnabled: Bool { k("chime-enabled") != 0 }
    var fullCharging: Bool { k("charge-to-full") == 1 }

    var helperRunning: Bool {
        guard let pid = k("helper-pid"), pid > 0 else { return false }
        return kill(pid_t(pid), 0) == 0 || errno == EPERM
    }

    /// What macOS's own battery management (through the VirtualSMC fork) is doing.
    var macOSHoldingAt: Int? {
        guard let l = num("LastRequestLimit", in: macOSLimit), l > 0, l < 100 else { return nil }
        return l
    }
    var macOSLimitSupported: Bool { (macOSLimit?["Supported"] as? Bool) ?? false }
    /// The EC's own battery percentage, as the VirtualSMC fork reads it (EC 0x98)
    var ecChargeLevel: Int? {
        guard let v = num("ECStateOfCharge", in: macOSLimit), v >= 0, v <= 100 else { return nil }
        return v
    }

    var cpuName: String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        return String(cString: buf).replacingOccurrences(of: " with Radeon Graphics", with: "")
    }

    // MARK: CPU tuning (kext 0.5.0 + the hwsmc-cpud root process)

    @Published private(set) var cpu: CPUStatus?
    private var cpuJSON = ""

    private func readCPUStatus() {
        guard let json = kext?["cpu-status"] as? String else { cpu = nil; cpuJSON = ""; return }
        guard json != cpuJSON else { return }
        cpuJSON = json
        cpu = json.data(using: .utf8).flatMap { try? JSONDecoder().decode(CPUStatus.self, from: $0) }
    }

    /// kext 0.5.1 or later (it relays the requests; 0.5.0 refused the status)
    var cpuRelaySupported: Bool {
        kext?["cpu-requests"] != nil && CPULimits.versionAtLeast(kextVersion, "0.5.1")
    }

    var cpuDaemonRunning: Bool {
        guard let pid = cpu?.pid, pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    var cpuReady: Bool { cpuRelaySupported && cpuDaemonRunning && cpu?.state == "ok" }

    /// The kexts are missing or too old: show where to get them.
    var cpuNeedsKexts: Bool {
        guard cpuRelaySupported, cpuDaemonRunning, let st = cpu?.state else { return false }
        return st == "noKext" || st == "noSMCAMD" || st == "oldKext"
    }

    /// The profile in force, if any.
    var cpuActiveProfile: CPUProfile? {
        guard let s = cpu?.selection else { return nil }
        switch s.kind {
        case "preset": return CPUPreset(rawValue: s.name)?.profile
        case "recommended": return CPURecommended.profile
        default: return cpu?.profiles.first { $0.name == s.name }
        }
    }

    func sendCPU(_ r: CPURequest) {
        let svc = Self.service("HuaweiSMCWMI")
        guard svc != 0 else { lastError = "The HuaweiSMC kext isn't loaded."; return }
        defer { IOObjectRelease(svc) }
        guard let d = try? JSONEncoder().encode(r), let json = String(data: d, encoding: .utf8) else { return }
        let ret = IORegistryEntrySetCFProperty(svc, "HWSMC-CPURequest" as CFString, json as CFString)
        if ret != KERN_SUCCESS {
            lastError = String(format: "The kext refused this request (0x%08x).", UInt32(bitPattern: ret))
            return
        }
        refreshSoon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refresh(details: false) }
    }

    // MARK: Actions

    func setPerf(_ on: Bool) { send("HWSMC-Perf", on ? 1 : 0); refreshSoon() }
    func setFnHotkeys(_ hotkeys: Bool) { send("HWSMC-FnPriority", hotkeys ? 0 : 1); refreshSoon() }
    func setHUD(_ on: Bool) { send("HWSMC-HUD", on ? 1 : 0); refreshSoon() }
    func setChime(_ on: Bool) { send("HWSMC-Chime", on ? 1 : 0); refreshSoon() }
    func setBacklightTimeout(_ s: Int) { send("HWSMC-KbdTimeout", s); refreshSoon() }
    func setChargeLimit(_ v: Int) { send("HWSMC-ChargeLimit", v); refreshSoon() }
    func chargeToFull(_ on: Bool) { send("HWSMC-ChargeToFull", on ? 1 : 0); refreshSoon() }
    /// The pane is sandboxed: the helper runs the uninstaller (it asks for an
    /// administrator password and quits System Settings when it's done).
    func requestUninstall() { send("HWSMC-HelperRequest", 1) }

    private func refreshSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refresh(details: false) }
    }
}

// MARK: - Formatting

enum Fmt {
    static let temperature: MeasurementFormatter = {
        let f = MeasurementFormatter()
        f.unitStyle = .short
        f.numberFormatter.maximumFractionDigits = 0
        return f
    }()

    static func temp(_ c: Int?) -> String {
        guard let c = c, c > 0 else { return "–" }
        return temperature.string(from: Measurement(value: Double(c), unit: UnitTemperature.celsius))
    }

    static let integer: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    static func int(_ v: Int) -> String { integer.string(from: NSNumber(value: v)) ?? "\(v)" }

    static func watts(_ w: Double) -> String { String(format: "%.1f W", w) }

    static func rpm(_ v: Int?) -> String {
        guard let v = v else { return "–" }
        return v == 0 ? "Off" : "\(int(v)) rpm"
    }

    static func date(_ iso: String?) -> String {
        guard let iso = iso else { return "–" }
        let p = DateFormatter()
        p.dateFormat = "yyyy-MM-dd"
        p.locale = Locale(identifier: "en_US_POSIX")
        guard let d = p.date(from: iso) else { return iso }
        return DateFormatter.localizedString(from: d, dateStyle: .long, timeStyle: .none)
    }

    static func timeout(_ s: Int) -> String {
        switch s {
        case 0: return "Never"
        case 60: return "1 minute"
        case 300: return "5 minutes"
        default: return "\(s) seconds"
        }
    }
}
