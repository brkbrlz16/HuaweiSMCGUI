// hwsmc-cpud: HuaweiSMC's CPU tuning process (a root LaunchDaemon).
//
// The AMDRyzenCPUPowerManagement kext (DrogaBox) takes writes from root
// only, and the settings pane runs sandboxed, so this process does the
// work. The pane queues requests in the HuaweiSMC kext ("cpu-requests",
// announced as event 0xC200); this process handles them, applies the
// profile in force and publishes its state as "cpu-status".
//
// It holds one connection to the AMD kext for its whole life: the kext
// gives the CPPC clock limits to the connection that set them, and lifts
// them when it closes.
//
// When it applies:
//   - when it starts (retrying while the kext is not ready), on a request,
//     2 s after every wake (sleep resets the SMU's limits), and 2 s after
//     Low Power Mode or Huawei's performance mode turns off;
//   - never while macOS Low Power Mode is on (notify key and /dev/xcpm, the
//     AMDRyzenLPMEnabler kext's device): the profile is held;
//   - while Huawei's performance mode is on, the profile is set aside:
//     boost on, no boost limit, no idle clock limit, EPP Performance,
//     cHTC 95 °C. The firmware sets the power limit itself.
//
// The idle clock limit is RyzenStatus' own mechanism (AutoEppService with a
// custom profile's limit, its window closed). Every 1.5 s one reading:
//   GPU > 60 %                          -> performance (GPU)
//   CPU < idle threshold and GPU < 30 % -> eco (idle)
//   CPU > busy threshold                -> performance
//   GPU > 30 %                          -> balance (GPU)
//   anything else                       -> balance
// A higher level applies at once; a lower one after 3 lower readings in a
// row (equal readings start the count again). The CPPC max perf is capped
// only while the settled level is eco. The GPU load is read every 10 s and
// smoothed as RyzenStatus does it (a rise of at most 20 points per reading,
// a slow fall), and counts as 0 after 3 failed reads. A value the kext
// refuses 3 times is left for 5 minutes.
//
// After every apply each value is read back, and the power limit is checked
// in the SMU's own table (PM table), published as "check".

import Foundation
import IOKit
import IOKit.pwr_mgt
import IOKit.ps
import IOKit.kext

let DAEMON_VERSION = "1.1.12"
let storePath = "/Library/Application Support/HuaweiSMC/cpu-tuning.json"
let EV_PERF_OFF: UInt32 = 0x2A0
let EV_PERF_ON: UInt32 = 0x2A1
let EV_CPU_REQUEST: UInt32 = 0xC200
var eventMessageType: UInt32 = 0xE3FF_8101

// IOReturn values (the C macros don't reach Swift)
let kRetNotReady = Int32(bitPattern: 0xE00002D8)
let kRetNotPrivileged = Int32(bitPattern: 0xE00002C1)
let kRetUnsupported = Int32(bitPattern: 0xE00002C7)
let kRetBadArgument = Int32(bitPattern: 0xE00002C2)
let kRetBusy = Int32(bitPattern: 0xE00002D5)
let kRetTimeout = Int32(bitPattern: 0xE00002D6)
// iokit_common_msg() values
let kMsgCanSystemSleep: UInt32 = 0xE0000270
let kMsgSystemWillSleep: UInt32 = 0xE0000280
let kMsgSystemHasPoweredOn: UInt32 = 0xE0000300

// AMD kext selectors (AMDRyzenCPUPMUserClient)
enum Sel {
    static let pstateClocks: UInt32 = 1     // struct out: float MHz per P-state, [0] = P0
    static let cpbRead: UInt32 = 11         // struct out: [0] supported, [1] on
    static let cpbWrite: UInt32 = 12
    static let eppRead: UInt32 = 23         // [0] CPPC active, [1] EPP in force
    static let eppWrite: UInt32 = 25
    static let cstate: UInt32 = 34          // [2] CC6 on, [4] can be switched on, [5] forbidden
    static let pptRead: UInt32 = 36         // PPT/TDC/EDC cache mW/mA/mA
    static let pptWrite: UInt32 = 41
    static let chtcRead: UInt32 = 45
    static let chtcWrite: UInt32 = 46
    static let c6Write: UInt32 = 61
    static let caps: UInt32 = 62            // [0] bitmask, [4] boost limit cache MHz
    static let boostWrite: UInt32 = 67
    static let rangeRead: UInt32 = 68       // mechanism, lowest, lowest nonlinear, nominal, highest, min, max, in force
    static let rangeWrite: UInt32 = 69
    static let metrics: UInt32 = 4          // struct out floats: package W, package °C, P-state, core clocks; [0] cores
    static let pmInfo: UInt32 = 56          // [0] version, [2] size, [5] valid, [6] age ms
    static let pmTable: UInt32 = 57         // op 1 = read a chunk at an offset, op 2 = capture now (root)
}

func dlog(_ s: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    FileHandle.standardError.write("[\(f.string(from: Date()))] \(s)\n".data(using: .utf8)!)
}

func hex(_ r: Int32) -> String { "0x" + String(UInt32(bitPattern: r), radix: 16) }

func describe(_ r: Int32) -> String {
    switch r {
    case kRetNotReady: return "the driver wasn't ready"
    case kRetNotPrivileged: return "not allowed"
    case kRetUnsupported: return "not supported by this CPU"
    case kRetBadArgument: return "value refused"
    case kRetBusy: return "the firmware was busy"
    case kRetTimeout: return "the firmware didn't answer"
    default: return "error \(hex(r))"
    }
}

// MARK: - Store

struct Store: Codable {
    /// A fresh install starts with the profile recommended for this laptop
    var selection: CPUSelection? = CPUSelection(kind: "recommended", name: CPURecommended.name)
    var manualEPP: Int?
    var profiles: [CPUProfile] = []
    var pauseIdleInLPM: Bool = false
    var idleThreshold: Int = CPULimits.defaultIdleThreshold
    var loadThreshold: Int = CPULimits.defaultLoadThreshold
    var idleLimitsEnabled: Bool = true

    init() {}

    /// Settings saved by an older version miss newer keys: keep what's there.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selection = try c.decodeIfPresent(CPUSelection.self, forKey: .selection)
        manualEPP = try c.decodeIfPresent(Int.self, forKey: .manualEPP)
        profiles = try c.decodeIfPresent([CPUProfile].self, forKey: .profiles) ?? []
        pauseIdleInLPM = try c.decodeIfPresent(Bool.self, forKey: .pauseIdleInLPM) ?? false
        idleThreshold = try c.decodeIfPresent(Int.self, forKey: .idleThreshold) ?? CPULimits.defaultIdleThreshold
        loadThreshold = try c.decodeIfPresent(Int.self, forKey: .loadThreshold) ?? CPULimits.defaultLoadThreshold
        idleLimitsEnabled = try c.decodeIfPresent(Bool.self, forKey: .idleLimitsEnabled) ?? true
    }
}

var store = Store()

func loadStore() {
    guard let d = FileManager.default.contents(atPath: storePath) else {
        dlog("no saved settings: starting with \(CPURecommended.name)")
        saveStore()
        return
    }
    guard let s = try? JSONDecoder().decode(Store.self, from: d) else {
        // don't overwrite it with the next change: it may hold custom profiles
        let aside = storePath + ".unreadable"
        try? FileManager.default.removeItem(atPath: aside)
        try? FileManager.default.moveItem(atPath: storePath, toPath: aside)
        dlog("the saved settings couldn't be read (kept as \(aside)): starting with \(CPURecommended.name)")
        return
    }
    store = s
}

func saveStore() {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let d = try? enc.encode(store) else { return }
    let url = URL(fileURLWithPath: storePath)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do { try d.write(to: url, options: .atomic) } catch { dlog("could not save settings: \(error)") }
}

// MARK: - HuaweiSMC kext

func findHuaweiSMC() -> io_service_t {
    IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("HuaweiSMCWMI"))
}

func getProp(_ service: io_service_t, _ key: String) -> Any? {
    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
}

var lastSetError: [String: Int32] = [:]

@discardableResult
func setKextProp(_ key: String, _ value: CFTypeRef) -> Bool {
    let svc = findHuaweiSMC()
    guard svc != 0 else { return false }
    defer { IOObjectRelease(svc) }
    let r = IORegistryEntrySetCFProperty(svc, key as CFString, value)
    // logged once per kind of failure, not on every retry
    if r != KERN_SUCCESS && lastSetError[key] != r {
        dlog("setting \(key) failed (\(hex(r)))\(r == kRetNotPrivileged ? ": HuaweiSMC kext 0.5.1 or later is needed" : "")")
    }
    lastSetError[key] = r == KERN_SUCCESS ? nil : r
    return r == KERN_SUCCESS
}

/// Huawei performance mode, as the EC holds it (refreshed first).
func readPerfMode() -> Bool {
    setKextProp("HWSMC-Refresh", NSNumber(value: 1))
    let svc = findHuaweiSMC()
    guard svc != 0 else { return false }
    defer { IOObjectRelease(svc) }
    return ((getProp(svc, "perf-mode") as? NSNumber)?.intValue ?? 0) == 1
}

// MARK: - AMD kext

var conn: io_connect_t = 0

func amdServicePresent(_ name: String) -> Bool {
    let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
    if s != 0 { IOObjectRelease(s); return true }
    return false
}

/// SMCAMDProcessor attaches to AMDRyzenCPUPowerManagement but never calls
/// registerService(), so a matching lookup can't find it: look among the
/// AMD kext's children in the registry instead.
func smcAMDProcessorPresent() -> Bool {
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AMDRyzenCPUPowerManagement"))
    guard svc != 0 else { return false }
    defer { IOObjectRelease(svc) }
    var it: io_iterator_t = 0
    guard IORegistryEntryGetChildIterator(svc, kIOServicePlane, &it) == KERN_SUCCESS else { return false }
    defer { IOObjectRelease(it) }
    var child = IOIteratorNext(it)
    while child != 0 {
        let found = IOObjectConformsTo(child, "SMCAMDProcessor") != 0
        IOObjectRelease(child)
        if found { return true }
        child = IOIteratorNext(it)
    }
    return false
}

/// A loaded kext's release version. The AMD kext's own version selector (8)
/// returns an internal number ("6"), so the bundle version is read instead,
/// as RyzenStatus does.
func loadedKextVersion(_ bundleID: String) -> String? {
    guard let all = KextManagerCopyLoadedKextInfo([bundleID] as CFArray, nil)?.takeRetainedValue() as? [String: Any],
          let k = all[bundleID] as? [String: Any] else { return nil }
    return (k["CFBundleShortVersionString"] as? String) ?? (k["CFBundleVersion"] as? String)
}

func openAMD() -> Bool {
    if conn != 0 { return true }
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AMDRyzenCPUPowerManagement"))
    guard svc != 0 else { return false }
    defer { IOObjectRelease(svc) }
    var c: io_connect_t = 0
    let r = IOServiceOpen(svc, mach_task_self_, 0, &c)
    if r != KERN_SUCCESS { dlog("could not open AMDRyzenCPUPowerManagement (\(hex(r)))"); return false }
    conn = c
    dlog("connected to AMDRyzenCPUPowerManagement")
    return true
}

func closeAMD() {
    if conn != 0 { IOServiceClose(conn); conn = 0 }
}

func scalarOut(_ sel: UInt32, _ count: Int) -> [UInt64]? {
    guard conn != 0 else { return nil }
    var out = [UInt64](repeating: 0, count: count)
    var n = UInt32(count)
    let r = IOConnectCallScalarMethod(conn, sel, nil, 0, &out, &n)
    guard r == KERN_SUCCESS else { return nil }
    return Array(out.prefix(Int(n)))
}

func structOut(_ sel: UInt32, _ size: Int) -> [UInt8]? {
    guard conn != 0 else { return nil }
    var buf = [UInt8](repeating: 0, count: size)
    var n = size
    let r = IOConnectCallStructMethod(conn, sel, nil, 0, &buf, &n)
    guard r == KERN_SUCCESS else { return nil }
    return Array(buf.prefix(n))
}

/// Scalars in, scalars and a structure out.
func callMethod(_ sel: UInt32, _ input: [UInt64], scalars: Int, bytes: Int) -> (Int32, [UInt64], [UInt8]) {
    guard conn != 0 else { return (kRetNotReady, [], []) }
    var inp = input
    var out = [UInt64](repeating: 0, count: max(scalars, 1))
    var n = UInt32(scalars)
    var buf = [UInt8](repeating: 0, count: max(bytes, 1))
    var size = bytes
    let r = IOConnectCallMethod(conn, sel, &inp, UInt32(inp.count), nil, 0, &out, &n, &buf, &size)
    return (r, Array(out.prefix(Int(n))), Array(buf.prefix(size)))
}

func scalarIn(_ sel: UInt32, _ input: [UInt64]) -> Int32 {
    guard conn != 0 else { return kRetNotReady }
    var inp = input
    var n: UInt32 = 0
    return IOConnectCallScalarMethod(conn, sel, &inp, UInt32(inp.count), nil, &n)
}

func u64(_ b: [UInt8], _ i: Int) -> UInt64 {
    guard b.count >= (i + 1) * 8 else { return 0 }
    var v: UInt64 = 0
    for k in 0..<8 { v |= UInt64(b[i * 8 + k]) << (8 * UInt64(k)) }
    return v
}

func f32(_ b: [UInt8], _ i: Int) -> Float {
    guard b.count >= (i + 1) * 4 else { return 0 }
    var bits: UInt32 = 0
    for k in 0..<4 { bits |= UInt32(b[i * 4 + k]) << (8 * UInt32(k)) }
    return Float(bitPattern: bits)
}

struct PerfRange {
    var lowest = 0, nominal = 0, highest = 0
    var baseMHz = 0.0
    var known: Bool { lowest > 0 && nominal >= lowest && highest >= nominal && baseMHz >= 400 }
    func perf(atMost mhz: Int) -> Int {
        let raw = (Double(mhz) * Double(nominal) / baseMHz).rounded(.down)
        return Int(min(max(raw, Double(lowest)), Double(highest)))
    }
    func mhz(_ perf: Int) -> Int { Int((Double(perf) * baseMHz / Double(nominal)).rounded()) }
}

/// What the AMD kext offers, read when connecting.
struct AMDInfo {
    var version = ""
    var caps: UInt64 = 0
    var cpbSupported = false
    var c6Possible = false
    var range = PerfRange()
    func has(_ bit: Int) -> Bool { caps & (1 << UInt64(bit)) != 0 }
    var apuLimit: Bool { has(1) }
    var chtc: Bool { has(2) }
    var boostLimit: Bool { has(9) }
    var c6: Bool { has(11) && c6Possible }
    var epp: Bool { has(12) }
    var cppcRange: Bool { has(13) && CPULimits.versionAtLeast(version, "3.41.0") }
    var idleRange: ClosedRange<Int>? {
        guard cppcRange, range.known else { return nil }
        let lo = range.mhz(range.lowest), hi = range.mhz(range.nominal)
        return hi > lo ? lo...hi : nil
    }
    /// The highest clock (rounded up to 100 MHz): the boost limit that limits nothing.
    var boostMaxMHz: Int {
        guard range.known else { return CPULimits.boostFallbackMHz.upperBound }
        return max(CPULimits.boostFallbackMHz.upperBound, (range.mhz(range.highest) + 99) / 100 * 100)
    }
}

var info = AMDInfo()
/// ok, noKext, noSMCAMD, oldKext, noAccess, starting
var amdState = "starting"
var amdMessage: String?

func readRange() {
    if let r = scalarOut(Sel.rangeRead, 8), r.count >= 5 {
        info.range.lowest = Int(r[1]); info.range.nominal = Int(r[3]); info.range.highest = Int(r[4])
    }
    if let b = structOut(Sel.pstateClocks, 32) { info.range.baseMHz = Double(f32(b, 0)) }
}

/// Connects and checks the kexts. True when writes can be tried.
func ensureAMD() -> Bool {
    guard amdServicePresent("AMDRyzenCPUPowerManagement") else {
        closeAMD()
        amdState = "noKext"
        amdMessage = "AMDRyzenCPUPowerManagement isn't loaded."
        return false
    }
    guard smcAMDProcessorPresent() else {
        amdState = "noSMCAMD"
        amdMessage = "SMCAMDProcessor isn't loaded. Install both kexts from the same release."
        return false
    }
    guard openAMD() else {
        amdState = "noAccess"
        amdMessage = "Couldn't connect to AMDRyzenCPUPowerManagement."
        return false
    }
    if info.version.isEmpty {
        info.version = loadedKextVersion("wtf.spinach.AMDRyzenCPUPowerManagement") ?? ""
    }
    guard CPULimits.versionAtLeast(info.version, CPULimits.minKextVersion) else {
        amdState = "oldKext"
        amdMessage = "AMDRyzenCPUPowerManagement \(info.version.isEmpty ? "(unknown version)" : info.version) is too old: \(CPULimits.minKextVersion) or later is needed."
        return false
    }
    // Droga: a mixed pair reads wrong values, so both must come from one release
    if let smc = loadedKextVersion("wtf.spinach.SMCAMDProcessor"), smc != info.version {
        amdState = "oldKext"
        amdMessage = "AMDRyzenCPUPowerManagement \(info.version) and SMCAMDProcessor \(smc) are from different releases. Install both from the same release."
        return false
    }
    if let c = scalarOut(Sel.caps, 5), !c.isEmpty { info.caps = c[0] }
    if let b = structOut(Sel.cpbRead, 16) { info.cpbSupported = u64(b, 0) != 0 }
    if let s = scalarOut(Sel.cstate, 6), s.count >= 6 { info.c6Possible = s[4] == 1 && s[5] == 0 }
    if !info.range.known { readRange() }
    amdState = "ok"
    amdMessage = nil
    return true
}

// MARK: - Writes

var failures: [String] = []

/// A write, tried again quietly while the driver isn't ready or the
/// firmware is busy or doesn't answer (the LPM kext may be restoring its own
/// values at the same moment). Anything else fails at once.
@discardableResult
func kextWrite(_ label: String, _ sel: UInt32, _ input: [UInt64]) -> Bool {
    var last: Int32 = kRetNotReady
    for delay in [0.0, 0.25, 0.5, 1.0, 2.0] {
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        last = scalarIn(sel, input)
        if last == KERN_SUCCESS { return true }
        guard [kRetNotReady, kRetBusy, kRetTimeout].contains(last) else { break }
    }
    if last == kRetNotPrivileged { amdState = "noAccess"; amdMessage = "The AMD kext refused the change." }
    let line = "\(label): \(describe(last))"
    if !failures.contains(line) { failures.append(line) }
    dlog("\(label) \(input) failed: \(describe(last))")
    return false
}

func clamp(_ v: Int, _ r: ClosedRange<Int>) -> Int { min(max(v, r.lowerBound), r.upperBound) }

var boostRange: ClosedRange<Int> { 1000...info.boostMaxMHz }

/// One profile, in RyzenStatus' order: CC6, boost, power limit, cHTC,
/// boost limit, then EPP (AMDRyzenLPMEnabler's Enforce mode treats an EPP
/// change as "a profile was just applied", so it comes last).
func applyProfile(_ p: CPUProfile) {
    if let on = p.c6Idle, info.c6 { kextWrite("Deep idle", Sel.c6Write, [on ? 1 : 0]) }
    if let on = p.cpb, info.cpbSupported { kextWrite("Boost", Sel.cpbWrite, [on ? 1 : 0]) }
    if let w = p.pptW, info.apuLimit {
        // APUs use PPT for STAPM/fast/slow and ignore TDC/EDC; the kext still checks them
        pptCompensation = nil
        kextWrite("Power limit", Sel.pptWrite, [UInt64(clamp(w, CPULimits.pptW)) * 1000, 100_000, 100_000])
    }
    if let c = p.chtcC, info.chtc { kextWrite("cHTC limit", Sel.chtcWrite, [UInt64(clamp(c, CPULimits.chtcC))]) }
    if info.boostLimit {
        if let m = p.boostLimitMHz {
            kextWrite("Boost clock", Sel.boostWrite, [UInt64(clamp(m, boostRange))])
        } else if let c = scalarOut(Sel.caps, 5), c.count >= 5, c[4] != 0, Int(c[4]) < info.boostMaxMHz {
            // the kext has no "off": a profile without a limit puts the CPU's own maximum back
            kextWrite("Boost clock", Sel.boostWrite, [UInt64(info.boostMaxMHz)])
        }
    }
    if let e = p.epp, info.epp { kextWrite("Energy preference", Sel.eppWrite, [UInt64(clamp(e, 0...255))]) }
}

/// Huawei performance mode: undo everything a profile holds back.
func applyPerformanceOverride() {
    idle.stop(lift: true)
    if info.cpbSupported { kextWrite("Boost", Sel.cpbWrite, [1]) }
    if info.chtc { kextWrite("cHTC limit", Sel.chtcWrite, [95]) }
    if info.boostLimit { kextWrite("Boost clock", Sel.boostWrite, [UInt64(info.boostMaxMHz)]) }
    if info.epp { kextWrite("Energy preference", Sel.eppWrite, [0]) }
}

func selectedProfile() -> CPUProfile? {
    guard let s = store.selection else { return nil }
    switch s.kind {
    case "preset": return CPUPreset(rawValue: s.name)?.profile
    case "recommended": return CPURecommended.profile
    case "custom": return store.profiles.first { $0.name == s.name }
    default: return nil
    }
}

var lpmOn = false
var perfOn = false
var heldReason: String? {
    guard store.selection != nil || store.manualEPP != nil else { return nil }
    return lpmOn ? "lowPowerMode" : perfOn ? "performanceMode" : nil
}

/// Applies what's in force now, following the Low Power Mode and
/// performance mode rules, and publishes the result.
func applyAll(_ reason: String) {
    failures = []
    clearCheck()
    guard ensureAMD() else { publish(); return }
    if lpmOn {
        dlog("\(reason): held while Low Power Mode is on")
        idle.update()
        publish()
        return
    }
    if perfOn {
        if store.selection != nil || store.manualEPP != nil {
            dlog("\(reason): performance mode is on, profile set aside")
            applyPerformanceOverride()
        }
        publish()
        return
    }
    if let p = selectedProfile() {
        dlog("\(reason): applying \(p.name)")
        applyProfile(p)
    }
    if let e = store.manualEPP, info.epp { kextWrite("Energy preference", Sel.eppWrite, [UInt64(clamp(e, 0...255))]) }
    if info.range.baseMHz < 400 || !info.range.known { readRange() }   // ACPI CPPC fills it after the first EPP write
    runCheck()
    idle.update()
    publish()
}

// MARK: - Idle clock limit

/// One reading of the load, as RyzenStatus' AutoEppPolicy names it.
enum LoadTarget {
    case gpuPerformance, performance, gpuActive, balanced, powerSave

    /// The preset level: eco 0 < balance 1 < performance 2.
    var rank: Int {
        switch self {
        case .powerSave: return 0
        case .gpuActive, .balanced: return 1
        case .performance, .gpuPerformance: return 2
        }
    }

    static let gpuHeavyLoad = 60.0
    static let gpuActiveLoad = 30.0
    static let stepDownPolls = 3

    static func of(cpu: Double, gpu: Double, idleThreshold: Double, loadThreshold: Double) -> LoadTarget {
        if gpu > gpuHeavyLoad { return .gpuPerformance }
        if cpu < idleThreshold && gpu < gpuActiveLoad { return .powerSave }
        if cpu > loadThreshold { return .performance }
        if gpu > gpuActiveLoad { return .gpuActive }
        return .balanced
    }

    /// Fast up, slow down: a higher or equal level applies at once (and
    /// starts the count again); a lower one after 3 lower readings in a row.
    static func settle(_ candidate: LoadTarget, current: LoadTarget?, pending: Int) -> (LoadTarget, Int) {
        guard let current, candidate.rank < current.rank else { return (candidate, 0) }
        let n = pending + 1
        return n >= stepDownPolls ? (candidate, 0) : (current, n)
    }
}

final class IdleLimit {
    var timer: DispatchSourceTimer?
    var prevTicks: [[UInt32]] = []
    var settled: LoadTarget? = nil       // nil: the next reading applies as it is
    var pending = 0
    var applied: Int? = nil              // max perf last taken by the kext; nil = unknown
    var mayBeCapped = false
    var refusals: [Int: Int] = [:]
    var givenUpAt: [Int: Date] = [:]
    // GPU: read every 10 s like RyzenStatus with its window closed
    static let gpuInterval: TimeInterval = 10
    var gpuUsage: Double? = nil          // 0...1, smoothed
    var gpuMisses = 0
    var gpuReadAt: TimeInterval = -.infinity

    /// The profile's limit, when the loop should run.
    var limitMHz: Int? {
        guard store.idleLimitsEnabled, !perfOn, !(lpmOn && store.pauseIdleInLPM), amdState == "ok",
              info.idleRange != nil, let m = selectedProfile()?.idleClockLimitMHz, m > 0 else { return nil }
        return m
    }

    func update() {
        if limitMHz != nil { start() } else { stop(lift: true) }
    }

    func start() {
        guard timer == nil else { return }
        settled = nil
        pending = 0
        prevTicks = []
        _ = cpuLoadPercent()                 // the first reading needs a starting point
        gpuUsage = nil
        gpuMisses = 0
        gpuReadAt = -.infinity
        sampleGPUIfDue()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 1.5, repeating: 1.5, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.poll() }
        t.resume()
        timer = t
        dlog("idle clock limit on")
    }

    func stop(lift: Bool) {
        if let t = timer { t.cancel(); timer = nil; dlog("idle clock limit off") }
        settled = nil
        pending = 0
        guard lift && mayBeCapped else { return }
        // the loop is off, so nothing else would try again: a refused lift
        // must not leave the CPU at its idle clock
        givenUpAt[0] = nil
        for attempt in 0..<5 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.2) }
            send(0)
            if !mayBeCapped { return }
            givenUpAt[0] = nil
        }
        dlog("the idle clock cap couldn't be lifted; trying again at the next change")
    }

    /// Wake or a kext reload: nothing written is known any more.
    func reset() {
        applied = nil
        refusals = [:]
        givenUpAt = [:]
        settled = nil
        pending = 0
    }

    /// Average core load (%) since the last call: (user + system + nice) / total per core.
    func cpuLoadPercent() -> Double? {
        var count: natural_t = 0
        var infoArray: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &infoArray, &infoCount) == KERN_SUCCESS,
              let arr = infoArray else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: arr), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.size)) }
        let n = Int(count)
        var now: [[UInt32]] = []
        for i in 0..<n {
            let base = i * Int(CPU_STATE_MAX)
            now.append([UInt32(bitPattern: arr[base + Int(CPU_STATE_USER)]),
                        UInt32(bitPattern: arr[base + Int(CPU_STATE_SYSTEM)]),
                        UInt32(bitPattern: arr[base + Int(CPU_STATE_IDLE)]),
                        UInt32(bitPattern: arr[base + Int(CPU_STATE_NICE)])])
        }
        defer { prevTicks = now }
        guard prevTicks.count == n, n > 0 else { return nil }
        var sum = 0.0
        for i in 0..<n {
            let d = (0..<4).map { Double(now[i][$0] &- prevTicks[i][$0]) }
            let total = d[0] + d[1] + d[2] + d[3]
            sum += total > 0 ? (d[0] + d[1] + d[3]) / total : 0
        }
        return sum * 100 / Double(n)
    }

    /// The GPU load as RyzenStatus reads it: the first accelerator with
    /// statistics, the first of these fields it has, a reading of 50 % or
    /// more ignored while the core clock is under 100 MHz. 0...1, or nil.
    func gpuLoadRaw() -> Double? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var stats: [String: Any]?
        var s = IOIteratorNext(it)
        while s != 0 {
            if stats == nil { stats = getProp(s, "PerformanceStatistics") as? [String: Any] }
            IOObjectRelease(s)
            s = IOIteratorNext(it)
        }
        guard let st = stats else { return nil }
        let clock = (st["Core Clock(MHz)"] as? NSNumber)?.doubleValue
        for key in ["Device Utilization %", "GPU Activity(%)", "GPU Core Utilization", "GPU Busy", "Hardware Activity"] {
            guard let raw = (st[key] as? NSNumber)?.doubleValue, raw.isFinite, raw >= 0 else { continue }
            let percent = key.contains("%") || raw > 1 ? raw : raw * 100
            guard percent <= 100 else { continue }
            if percent >= 50, let c = clock, c < 100 { continue }
            return percent / 100
        }
        return nil
    }

    /// Every 10 s: RyzenStatus' stabilizedGPUUsage (no earlier value: 95 %
    /// or more reads as 0; a rise of at most 20 points; a fall to
    /// 35 % old + 65 % new), and nothing after 3 failed reads in a row.
    func sampleGPUIfDue() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - gpuReadAt >= IdleLimit.gpuInterval - 0.2 else { return }
        gpuReadAt = now
        if let raw = gpuLoadRaw() {
            let v = raw.isFinite ? max(0, min(1, raw)) : 0
            if let prev = gpuUsage {
                let base = max(0, min(1, prev))
                gpuUsage = v > base ? min(v, base + 0.20) : base * 0.35 + v * 0.65
            } else {
                gpuUsage = v >= 0.95 ? 0 : v
            }
            gpuMisses = 0
        } else if gpuMisses < 3 {
            gpuMisses += 1
        } else {
            gpuUsage = nil
        }
    }

    func poll() {
        guard let limit = limitMHz, let range = info.idleRange else { stop(lift: true); return }
        sampleGPUIfDue()
        guard let cpu = cpuLoadPercent() else { return }
        let gpu = (gpuUsage ?? 0) * 100
        let candidate = LoadTarget.of(cpu: cpu, gpu: gpu, idleThreshold: Double(store.idleThreshold),
                                      loadThreshold: Double(store.loadThreshold))
        let next = LoadTarget.settle(candidate, current: settled, pending: pending)
        settled = next.0
        pending = next.1
        var maxPerf = 0
        if settled?.rank == 0 {
            let perf = info.range.perf(atMost: clamp(limit, range))
            maxPerf = perf >= info.range.highest ? 0 : perf
        }
        if maxPerf != applied { send(maxPerf) }
    }

    func send(_ maxPerf: Int) {
        if let since = givenUpAt[maxPerf] {
            if Date().timeIntervalSince(since) < 300 { return }
            givenUpAt[maxPerf] = nil
            refusals[maxPerf] = 0
        }
        if maxPerf != 0 { mayBeCapped = true }
        let r = scalarIn(Sel.rangeWrite, [0, UInt64(maxPerf)])
        if r == KERN_SUCCESS {
            applied = maxPerf
            refusals = [:]
            if maxPerf == 0 { mayBeCapped = false }
        } else {
            applied = nil
            let n = (refusals[maxPerf] ?? 0) + 1
            refusals[maxPerf] = n
            if n >= 3 {
                givenUpAt[maxPerf] = Date()
                dlog("the kext refused max perf \(maxPerf) \(n) times (\(describe(r))); trying again in 5 minutes")
            }
        }
    }
}

let idle = IdleLimit()

// MARK: - Read-back

/// The head of the SMU's PM table, captured now. Renoir/Cezanne tables
/// (versions 0x37xxxx and 0x40xxxx) start with STAPM limit/value, fast
/// limit/value, slow limit/value as 4-byte floats in W (RyzenAdj's map).
/// Nil with the reason when it can't be read.
func capturePMHead() -> (floats: [Float]?, note: String?) {
    // right after a wake or a write the firmware may not answer at once
    var rc: Int32 = KERN_SUCCESS
    for attempt in 0..<5 {
        if attempt > 0 { Thread.sleep(forTimeInterval: 0.3) }
        rc = callMethod(Sel.pmTable, [2], scalars: 1, bytes: 0).0
        if rc == KERN_SUCCESS { break }
    }
    if rc != KERN_SUCCESS { return (nil, "the PM table couldn't be captured (\(describe(rc)))") }
    guard let i = scalarOut(Sel.pmInfo, 8), i.count >= 6, i[5] == 1, i[2] >= 0x48 else {
        return (nil, "the PM table isn't available")
    }
    let family = (i[0] >> 16) & 0xFF
    guard family == 0x37 || family == 0x40 else {
        return (nil, String(format: "PM table version %06llX isn't a Renoir/Cezanne layout", i[0]))
    }
    let (r, _, b) = callMethod(Sel.pmTable, [1, 0], scalars: 0, bytes: 0x48)
    guard r == KERN_SUCCESS, b.count >= 0x48 else { return (nil, "the PM table couldn't be read (\(describe(r)))") }
    return ((0..<18).map { f32(b, $0) }, nil)
}

var lastCheck: CPUCheck?

/// The power limit sent to make up for the firmware's cut, and its percentage.
var pptCompensation: (sentMW: Int, percent: Int, targetW: Int)?

/// After sleep Huawei's firmware holds the fast and slow limits at a fixed
/// share (80 %) of what's asked, until the next restart. When the PM table
/// shows that, ask for target / share so fast and slow land on the target
/// (STAPM then sits above it, which changes nothing: the slow limit keeps
/// the power under the target long before STAPM's long average gets there).
/// Nothing is sent when the firmware takes the limit as it is.
func compensatePPT(_ p: CPUProfile?) {
    guard pptCompensation == nil, let asked = p?.pptW, info.apuLimit, let f = capturePMHead().floats else { return }
    let want = Double(clamp(asked, CPULimits.pptW))
    let stapm = Double(f[0]), low = Double(min(f[2], f[4]))
    guard stapm.isFinite, low.isFinite, stapm > 0, low > 0, stapm < 250,
          abs(stapm - want) <= 1, low < want - 0.5 else { return }
    let share = low / stapm
    guard share >= 0.6, share <= 0.97 else { return }
    let mw = min(Int((want * 1000 / share).rounded()), 110_000)
    let pct = Int((share * 100).rounded())
    dlog("the firmware holds fast and slow at \(pct) % (\(Int(low.rounded())) W): sending \(mw / 1000) W for \(Int(want)) W")
    if kextWrite("Power limit", Sel.pptWrite, [UInt64(mw), 100_000, 100_000]) {
        pptCompensation = (mw, pct, Int(want))
    }
}

/// Reads back what the profile (and any manual EPP) asked for.
func verify(_ p: CPUProfile?) -> CPUCheck? {
    guard amdState == "ok", p != nil || store.manualEPP != nil else { return nil }
    var c = CPUCheck(confirmed: [], mismatches: [], pmLimitsW: nil, pmNote: nil)
    func note(_ same: Bool, _ ok: String, _ bad: String) {
        if same { c.confirmed.append(ok) } else { c.mismatches.append(bad) }
    }
    func onOff(_ b: Bool) -> String { b ? "on" : "off" }
    if let want = p?.c6Idle, info.c6, let s = scalarOut(Sel.cstate, 6), s.count >= 3 {
        let on = s[2] == 1
        note(on == want, "Deep idle (CC6) \(onOff(want))", "Deep idle (CC6): asked \(onOff(want)), the CPU has it \(onOff(on))")
    }
    if let want = p?.cpb, info.cpbSupported, let b = structOut(Sel.cpbRead, 16) {
        let on = u64(b, 1) != 0
        note(on == want, "Boost \(onOff(want))", "Boost: asked \(onOff(want)), the CPU has it \(onOff(on))")
    }
    if let asked = store.manualEPP ?? p?.epp, info.epp, let e = scalarOut(Sel.eppRead, 2), e.count >= 2 {
        let want = clamp(asked, 0...255)
        if e[0] != 1 {
            c.mismatches.append("EPP: CPPC isn't active, so the CPU doesn't use it")
        } else if e[1] == 255, want != 255, let t = packageTempC(), t >= 84 {
            // the kext's heat guard: on over 95 °C, off under 85 °C, and it
            // puts the EPP it was last given back by itself
            c.eppHeldAtC = Int(t.rounded())
            c.eppWaiting = want
        } else {
            note(Int(e[1]) == want, "EPP \(want)", "EPP: asked \(want), the CPU holds \(e[1])")
        }
    }
    if let asked = p?.chtcC, info.chtc, let t = scalarOut(Sel.chtcRead, 1), !t.isEmpty {
        let want = clamp(asked, CPULimits.chtcC)
        note(Int(t[0]) == want, "cHTC \(want) °C", "cHTC: asked \(want) °C, the kext holds \(t[0]) °C")
    }
    if let asked = p?.pptW, info.apuLimit {
        let want = clamp(asked, CPULimits.pptW)
        let pm = capturePMHead()
        if let f = pm.floats {
            let limits = [f[0], f[2], f[4]]
            if limits.allSatisfy({ $0.isFinite && $0 > 0 && $0 < 250 }) {
                let w = limits.map { Int($0.rounded()) }
                c.pmLimitsW = w
                if let comp = pptCompensation {
                    let sent = Int((Double(comp.sentMW) / 1000).rounded())
                    let same = abs(w[1] - want) <= 1 && abs(w[2] - want) <= 1
                    note(same, "Power limit \(want) W (fast and slow; \(sent) W sent for the firmware's \(comp.percent) % after sleep)",
                         "Power limit: asked \(want) W, sent \(sent) W for the firmware's \(comp.percent) % after sleep, it holds fast \(w[1]) W, slow \(w[2]) W")
                } else {
                    let same = w.allSatisfy { abs($0 - want) <= 1 }
                    note(same, "Power limit \(want) W (STAPM, fast and slow)",
                         "Power limit: asked \(want) W, the firmware holds STAPM \(w[0]) W, fast \(w[1]) W, slow \(w[2]) W")
                }
            } else {
                c.pmNote = "the PM table's limits didn't look right"
            }
        } else {
            c.pmNote = pm.note
        }
        if c.pmLimitsW == nil, let k = scalarOut(Sel.pptRead, 3), !k.isEmpty {
            let w = Int((k[0] + 500) / 1000)
            let sent = pptCompensation.map { Int((Double($0.sentMW) / 1000).rounded()) } ?? want
            note(w == sent, "Power limit \(want) W (the driver's record)", "Power limit: asked \(sent) W, the driver recorded \(w) W")
        }
    }
    return c
}

/// The package temperature the kext's heat guard goes by.
func packageTempC() -> Double? {
    let (rc, _, m) = callMethod(Sel.metrics, [], scalars: 1, bytes: 67 * 4)
    guard rc == KERN_SUCCESS, m.count >= 8 else { return nil }
    let t = Double(f32(m, 1))
    return t.isFinite && t > 0 && t < 150 ? t : nil
}

var recheckItem: DispatchWorkItem?
var recheckTries = 0

/// Nothing of ours is in force any more (or it's about to be applied again).
func clearCheck() {
    recheckItem?.cancel()
    recheckItem = nil
    recheckTries = 0
    lastCheck = nil
}

/// Checks what's in force, making up for the firmware's cut first when
/// that's needed, and logs what changed since the last check.
func runCheck() {
    recheckItem?.cancel()
    recheckItem = nil
    let before = lastCheck
    compensatePPT(selectedProfile())
    lastCheck = verify(selectedProfile())
    guard let c = lastCheck else { return }
    if before == nil || before?.mismatches != c.mismatches || (before?.eppHeldAtC == nil) != (c.eppHeldAtC == nil) {
        for m in c.mismatches { dlog("check: \(m)") }
        if let t = c.eppHeldAtC, let e = c.eppWaiting {
            dlog("check: the CPU is at \(t) °C, so the AMD kext holds EPP at Power Save; \(e) comes back once it cools")
        }
        if c.mismatches.isEmpty, c.eppHeldAtC == nil, !c.confirmed.isEmpty { dlog("check: confirmed by the CPU") }
    }
    // Again in 30 s: while the heat guard holds EPP until it lets go, for
    // anything else that didn't check out 5 times at most. No timer otherwise.
    if c.eppHeldAtC == nil {
        guard !c.mismatches.isEmpty || c.pmNote != nil, recheckTries < 5 else { return }
        recheckTries += 1
    }
    let w = DispatchWorkItem { if recheck() { publish() } }
    recheckItem = w
    DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
}

/// Another look at a check that wasn't clean; nothing is applied again.
func recheck() -> Bool {
    guard let c = lastCheck, !lpmOn, !perfOn, amdState == "ok",
          !c.mismatches.isEmpty || c.eppHeldAtC != nil || c.pmNote != nil else { return false }
    runCheck()
    return true
}

// MARK: - Status

var lastStatusJSON = ""

func readLive() -> CPULive? {
    guard amdState == "ok" else { return nil }
    var l = CPULive()
    if let b = structOut(Sel.cpbRead, 16), u64(b, 0) != 0 { l.cpb = u64(b, 1) != 0 }
    if let s = scalarOut(Sel.cstate, 6), s.count >= 3 { l.c6 = s[2] == 1 }
    if let e = scalarOut(Sel.eppRead, 2), e.count >= 2 { l.cppcActive = e[0] == 1; l.epp = Int(e[1]) }
    if let p = scalarOut(Sel.pptRead, 3), !p.isEmpty, p[0] != 0 {
        l.pptW = Int((p[0] + 500) / 1000)
        if let comp = pptCompensation, Int(p[0]) == comp.sentMW {
            l.pptSentW = l.pptW
            l.firmwarePercent = comp.percent
            l.pptW = comp.targetW
        }
    }
    if let c = scalarOut(Sel.chtcRead, 1), !c.isEmpty, c[0] != 0 { l.chtcC = Int(c[0]) }
    if let c = scalarOut(Sel.caps, 5), c.count >= 5, c[4] != 0 { l.boostLimitMHz = Int(c[4]) }
    return l
}

var lastLoggedState = ""

func publish() {
    let stateLine = amdState + (amdMessage.map { ": \($0)" } ?? "")
    if stateLine != lastLoggedState {
        dlog("AMD kexts: \(stateLine)\(info.version.isEmpty ? "" : " (AMDRyzenCPUPowerManagement \(info.version))")")
        lastLoggedState = stateLine
    }
    let ok = amdState == "ok"
    let caps = ok ? CPUCaps(ppt: info.apuLimit, chtc: info.chtc, boostLimit: info.boostLimit, c6: info.c6,
                            cpb: info.cpbSupported, epp: info.epp, idleLimit: info.idleRange != nil) : nil
    let st = CPUStatus(daemonVersion: DAEMON_VERSION, pid: getpid(), state: amdState, message: amdMessage,
                       kextVersion: info.version.isEmpty ? nil : info.version,
                       caps: caps, live: readLive(), selection: store.selection, manualEPP: store.manualEPP,
                       held: heldReason, profiles: store.profiles, pauseIdleInLPM: store.pauseIdleInLPM,
                       idleThreshold: store.idleThreshold,
                       idleRangeMHz: info.idleRange.map { [$0.lowerBound, $0.upperBound] },
                       boostRangeMHz: ok ? [boostRange.lowerBound, boostRange.upperBound] : nil,
                       failures: failures, loadThreshold: store.loadThreshold,
                       idleLimitsEnabled: store.idleLimitsEnabled, check: lastCheck)
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys]
    guard let d = try? enc.encode(st), let json = String(data: d, encoding: .utf8) else { return }
    if json == lastStatusJSON { return }
    if setKextProp("HWSMC-CPUStatus", json as CFString) { lastStatusJSON = json }
}

// MARK: - Requests

func sanitized(_ p: CPUProfile) -> CPUProfile {
    var q = p
    q.name = String(p.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(CPULimits.maxNameLength))
    if let v = q.pptW { q.pptW = clamp(v, CPULimits.pptW) }
    if let v = q.chtcC { q.chtcC = clamp(v, CPULimits.chtcC) }
    if let v = q.boostLimitMHz { q.boostLimitMHz = clamp(v, 400...8000) }
    if let v = q.epp { q.epp = clamp(v, 0...255) }
    if let v = q.idleClockLimitMHz { q.idleClockLimitMHz = v <= 0 ? nil : clamp(v, 400...8000) }
    return q
}

func isReservedName(_ n: String) -> Bool {
    n == CPURecommended.name || CPUPreset(rawValue: n) != nil
}

/// Handles one request; true when the profile in force may have changed.
func handle(_ r: CPURequest) -> Bool {
    switch r.op {
    case "apply":
        guard let kind = r.kind, let name = r.name else { return false }
        let valid: Bool
        switch kind {
        case "preset": valid = CPUPreset(rawValue: name) != nil
        case "recommended": valid = true
        case "custom": valid = store.profiles.contains { $0.name == name }
        default: valid = false
        }
        guard valid else { return false }
        store.selection = CPUSelection(kind: kind, name: kind == "recommended" ? CPURecommended.name : name)
        store.manualEPP = nil
        saveStore()
        return true
    case "stop":
        store.selection = nil
        store.manualEPP = nil
        saveStore()
        failures = []
        idle.stop(lift: true)
        clearCheck()
        return false
    case "epp":
        guard let e = r.epp else { return false }
        store.manualEPP = clamp(e, 0...255)
        saveStore()
        if heldReason == nil, amdState == "ok", info.epp {
            failures.removeAll { $0.hasPrefix("Energy preference") }
            clearCheck()
            kextWrite("Energy preference", Sel.eppWrite, [UInt64(clamp(e, 0...255))])
            runCheck()
        }
        return false
    case "save":
        guard let p = r.profile else { return false }
        let q = sanitized(p)
        guard !q.name.isEmpty, !isReservedName(q.name) else { return false }
        let old = r.oldName ?? q.name
        var affectsSelection = store.selection?.kind == "custom" && (store.selection?.name == old || store.selection?.name == q.name)
        if let i = store.profiles.firstIndex(where: { $0.name == old }) {
            store.profiles[i] = q
            // a rename onto another profile's name replaces that one
            store.profiles = store.profiles.enumerated()
                .filter { $0.offset == i || $0.element.name != q.name }
                .map { $0.element }
        } else if let i = store.profiles.firstIndex(where: { $0.name == q.name }) {
            store.profiles[i] = q
        } else if store.profiles.count < CPULimits.maxProfiles {
            store.profiles.append(q)
        } else { affectsSelection = false }
        if affectsSelection { store.selection = CPUSelection(kind: "custom", name: q.name) }
        saveStore()
        return affectsSelection
    case "delete":
        guard let name = r.name else { return false }
        store.profiles.removeAll { $0.name == name }
        if store.selection?.kind == "custom" && store.selection?.name == name {
            store.selection = nil
            idle.stop(lift: true)
            clearCheck()
        }
        saveStore()
        return false
    case "import":
        var changed = false
        for p in r.profiles ?? [] {
            var q = sanitized(p)
            guard !q.name.isEmpty else { continue }
            if isReservedName(q.name) { q.name = String((q.name + " (imported)").prefix(CPULimits.maxNameLength)) }
            if let i = store.profiles.firstIndex(where: { $0.name == q.name }) {
                store.profiles[i] = q
                if store.selection?.kind == "custom" && store.selection?.name == q.name { changed = true }
            } else if store.profiles.count < CPULimits.maxProfiles {
                store.profiles.append(q)
            }
        }
        saveStore()
        return changed
    case "pauseIdleInLPM":
        store.pauseIdleInLPM = r.flag ?? false
        saveStore()
        idle.update()
        return false
    case "idleThreshold":
        guard let v = r.value else { return false }
        store.idleThreshold = clamp(v, CPULimits.idleThreshold)
        saveStore()
        return false
    case "loadThreshold":
        guard let v = r.value else { return false }
        store.loadThreshold = clamp(v, CPULimits.loadThreshold)
        saveStore()
        return false
    case "idleLimits":
        store.idleLimitsEnabled = r.flag ?? true
        saveStore()
        idle.update()
        return false
    default:            // refresh: the sheet was opened, so don't show it an old warning
        if ensureAMD() { _ = recheck() }
        return false
    }
}

func processRequests() {
    let svc = findHuaweiSMC()
    guard svc != 0 else { return }
    let list = (getProp(svc, "cpu-requests") as? [String]) ?? []
    IOObjectRelease(svc)
    guard !list.isEmpty else { return }
    var reapply = false
    let dec = JSONDecoder()
    for s in list {
        guard let d = s.data(using: .utf8), let r = try? dec.decode(CPURequest.self, from: d) else {
            dlog("ignored a request that couldn't be read")
            continue
        }
        dlog("request: \(r.op)\(r.name.map { " \($0)" } ?? "")")
        if handle(r) { reapply = true }
    }
    setKextProp("HWSMC-CPURequestDone", NSNumber(value: list.count))
    if reapply {
        applyAll("request")
    } else {
        _ = ensureAMD()
        idle.update()
        publish()
    }
}

// MARK: - Events

var notifyPort: IONotificationPortRef?
var interest: io_object_t = 0
var rootPort: io_connect_t = 0
var powerNotifier: io_object_t = 0
var pendingApply: DispatchWorkItem?

/// Applies after a delay; a newer request replaces an older one. Performance
/// mode is read when it applies, not before: plugging in usually turns Low
/// Power Mode off too, and whichever of the two applies must know about it.
func applyLater(_ seconds: Double, _ reason: String) {
    pendingApply?.cancel()
    let w = DispatchWorkItem {
        let now = readPerfMode()
        if now != perfOn { dlog("performance mode \(now ? "on" : "off")") }
        perfOn = now
        applyAll(reason)
    }
    pendingApply = w
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
}

func handleKextEvent(_ code: UInt32) {
    switch code {
    case EV_CPU_REQUEST:
        processRequests()
    case EV_PERF_ON:
        guard !perfOn else { return }
        perfOn = true
        dlog("performance mode on")
        applyAll("performance mode on")
    case EV_PERF_OFF:
        guard perfOn else { return }
        perfOn = false
        dlog("performance mode off")
        applyLater(2, "performance mode off")       // the firmware sets its own limit first
    default:
        break
    }
}

func attachToHuaweiSMC() -> Bool {
    let svc = findHuaweiSMC()
    guard svc != 0 else { return false }
    defer { IOObjectRelease(svc) }
    if let t = getProp(svc, "event-message-type") as? NSNumber { eventMessageType = t.uint32Value }
    notifyPort = IONotificationPortCreate(kIOMainPortDefault)
    IONotificationPortSetDispatchQueue(notifyPort, DispatchQueue.main)
    let cb: IOServiceInterestCallback = { _, _, messageType, argument in
        if messageType == eventMessageType {
            handleKextEvent(UInt32(truncatingIfNeeded: UInt(bitPattern: argument)))
        }
    }
    let r = IOServiceAddInterestNotification(notifyPort, svc, kIOGeneralInterest, cb, nil, &interest)
    if r != KERN_SUCCESS { dlog("could not listen to HuaweiSMC (\(hex(r)))"); return false }
    dlog("listening to HuaweiSMC events")
    return true
}

func registerPower() {
    var port: IONotificationPortRef?
    let cb: IOServiceInterestCallback = { _, _, messageType, argument in
        switch messageType {
        case kMsgCanSystemSleep, kMsgSystemWillSleep:
            IOAllowPowerChange(rootPort, Int(bitPattern: argument))
        case kMsgSystemHasPoweredOn:
            idle.reset()
            clearCheck()                             // the SMU's limits are gone until the apply below
            pptCompensation = nil
            perfOn = readPerfMode()                  // the firmware turns it off on sleep
            applyLater(2, "wake")                    // sleep resets the SMU's limits
        default:
            break
        }
    }
    rootPort = IORegisterForSystemPower(nil, &port, cb, &powerNotifier)
    if rootPort == 0 { dlog("could not register for sleep and wake"); return }
    IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
}

/// The charger was connected or removed. Huawei's firmware loads its own power
/// limits at that moment (and may turn performance mode off, which needs the
/// charger); the AMD kext doesn't notice, so the profile is applied again.
/// Only the AC state matters: the battery percentage updates in between
/// apply nothing.
var lastOnAC: Bool?

func onACNow() -> Bool {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let src = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
    return (src as String) == kIOPSACPowerValue
}

func powerSourceChanged() {
    let ac = onACNow()
    let before = lastOnAC
    lastOnAC = ac
    guard let before, before != ac else { return }
    applyLater(3, "charger \(ac ? "connected" : "removed")")
}

/// macOS Low Power Mode counts only with AMDRyzenLPMEnabler loaded: without
/// it the setting can read as on while nothing acts on it.
func readLPM() -> Bool {
    ProcessInfo.processInfo.isLowPowerModeEnabled && FileManager.default.fileExists(atPath: "/dev/xcpm")
}

func lpmChanged() {
    let now = readLPM()
    guard now != lpmOn else { return }
    lpmOn = now
    dlog("Low Power Mode \(now ? "on" : "off")")
    if now {
        clearCheck()                                // the LPM kext sets its own values now
        idle.update()
        publish()
    } else {
        applyLater(2, "Low Power Mode off")         // the LPM kext restores its saved values first
    }
}

// MARK: - Main

if CommandLine.arguments.count > 1 && CommandLine.arguments[1] == "--version" {
    print(DAEMON_VERSION)
    exit(0)
}
guard getuid() == 0 else {
    FileHandle.standardError.write("hwsmc-cpud runs as root (it is started by launchd)\n".data(using: .utf8)!)
    exit(1)
}

dlog("hwsmc-cpud \(DAEMON_VERSION) starting")
loadStore()
lpmOn = readLPM()
NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil,
                                       queue: .main) { _ in lpmChanged() }
registerPower()
lastOnAC = onACNow()
if let src = IOPSNotificationCreateRunLoopSource({ _ in powerSourceChanged() }, nil)?.takeRetainedValue() {
    CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
}
signal(SIGTERM, SIG_IGN)
let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termSource.setEventHandler {
    idle.stop(lift: true)
    closeAMD()
    dlog("stopped")
    exit(0)
}
termSource.resume()

/// Start-up: wait for both kexts (they may still be starting), then apply.
var startAttempts = 0
func startUp() {
    startAttempts += 1
    let attached = interest != 0 || attachToHuaweiSMC()
    if attached {
        perfOn = readPerfMode()
        if ensureAMD() {
            applyAll("start")
            processRequests()
            return
        }
        publish()
    }
    if startAttempts < 60 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { startUp() }
    } else {
        dlog("giving up waiting: \(amdMessage ?? "HuaweiSMC kext not found")")
    }
}
startUp()
// The main run loop also runs the main dispatch queue; the timer keeps the
// loop alive even if no other run loop source exists.
let keepAlive = Timer(timeInterval: 86_400, repeats: true) { _ in }
RunLoop.main.add(keepAlive, forMode: .default)
CFRunLoopRun()
