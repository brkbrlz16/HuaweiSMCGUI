// CPU tuning: profiles, presets and the messages between the settings pane
// and HuaweiSMC's root process (hwsmc-cpud). Compiled into both.
//
// The levers are those of DrogaBox's AMDRyzenCPUPowerManagement kext
// (github.com/DrogaBox/ryzenstatus-utils). The profile fields use the same
// names as RyzenStatus' profile export, so its files can be imported and
// ours read back there. The preset power values are ZenTune's for H-series
// mobile APUs, the class of this laptop's Ryzen 7 5800H.

import Foundation

/// One profile. Every setting is optional: nil means "not touched".
struct CPUProfile: Codable, Equatable, Identifiable {
    var name: String
    var c6Idle: Bool? = nil             // deep idle (CC6)
    var cpb: Bool? = nil                // Core Performance Boost
    var lpm: Bool? = nil                // legacy Zen 1/2 LPM: kept from imports, never applied here
    var pptW: Int? = nil                // package power limit (STAPM/fast/slow on APUs)
    var tdcA: Int? = nil                // desktop only: kept from imports, never applied here
    var edcA: Int? = nil                // desktop only: kept from imports, never applied here
    var chtcC: Int? = nil               // cHTC temperature limit
    var pboScalarX100: Int? = nil       // kept from imports, never applied here
    var coAll: Int? = nil               // kept from imports, never applied here
    var boostLimitMHz: Int? = nil       // maximum boost clock
    var epp: Int? = nil                 // energy preference 0...255
    var idleClockLimitMHz: Int? = nil   // clock cap while the CPU is idle

    var id: String { name }
}

enum CPUPreset: String, CaseIterable, Identifiable {
    case eco = "Eco"
    case balance = "Balance"
    case performance = "Performance"
    case extreme = "Extreme"

    var id: String { rawValue }

    var profile: CPUProfile {
        switch self {
        case .eco:
            return CPUProfile(name: rawValue, c6Idle: true, cpb: false, pptW: 6, chtcC: 95,
                              epp: 255, idleClockLimitMHz: 600)
        case .balance:
            return CPUProfile(name: rawValue, c6Idle: true, cpb: true, pptW: 45, chtcC: 95, epp: 128)
        case .performance:
            return CPUProfile(name: rawValue, c6Idle: false, cpb: true, pptW: 55, chtcC: 95, epp: 32)
        case .extreme:
            return CPUProfile(name: rawValue, c6Idle: false, cpb: true, pptW: 65, chtcC: 95, epp: 0)
        }
    }

    var symbol: String {
        switch self {
        case .eco: return "leaf.fill"
        case .balance: return "scalemass.fill"
        case .performance: return "bolt.fill"
        case .extreme: return "flame.fill"
        }
    }
}

enum CPURecommended {
    static let name = "Recommended for this laptop"
    static let profile = CPUProfile(name: name, c6Idle: true, cpb: false, pptW: 40,
                                    epp: 170, idleClockLimitMHz: 600)
}

/// Which profile is in force.
struct CPUSelection: Codable, Equatable {
    var kind: String        // "preset", "recommended" or "custom"
    var name: String
}

/// A request from the pane, queued in the kext ("cpu-requests").
struct CPURequest: Codable {
    var op: String                      // apply, stop, epp, save, delete, import, pauseIdleInLPM,
                                        // idleThreshold, loadThreshold, idleLimits, refresh
    var kind: String? = nil
    var name: String? = nil
    var oldName: String? = nil
    var profile: CPUProfile? = nil
    var profiles: [CPUProfile]? = nil
    var epp: Int? = nil
    var flag: Bool? = nil
    var value: Int? = nil               // idleThreshold, loadThreshold
}

struct CPUCaps: Codable, Equatable {
    var ppt: Bool
    var chtc: Bool
    var boostLimit: Bool
    var c6: Bool
    var cpb: Bool
    var epp: Bool
    var idleLimit: Bool
}

/// What the AMD kext holds now.
struct CPULive: Codable, Equatable {
    var cpb: Bool?
    var c6: Bool?
    var cppcActive: Bool?
    var epp: Int?
    /// The power limit in force. When it's compensated (below), the profile's
    /// own limit, which is what the fast and slow limits land on.
    var pptW: Int?
    var chtcC: Int?
    var boostLimitMHz: Int?
    /// Huawei's firmware cuts the fast and slow limits after sleep (to 80 %):
    /// the power limit actually sent (W) to make up for it, and the firmware's percentage
    var pptSentW: Int? = nil
    var firmwarePercent: Int? = nil
}

/// What the CPU confirmed after the last apply: each value read back from
/// the kext, and the power limits from the SMU's own table (PM table).
struct CPUCheck: Codable, Equatable {
    /// Values the CPU holds as the profile asked ("Boost off", "EPP 170"...)
    var confirmed: [String]
    /// Values the CPU holds differently ("Power limit: asked 40 W, the firmware holds 35 W")
    var mismatches: [String]
    /// STAPM, fast and slow limits in W from the PM table, when it could be read
    var pmLimitsW: [Int]?
    /// Why the power limit couldn't be checked against the PM table, if it couldn't
    var pmNote: String?
    /// The AMD kext's heat guard holds EPP at Power Save (over 95 °C until
    /// under 85 °C): the temperature at the last check, and the EPP that
    /// comes back by itself
    var eppHeldAtC: Int? = nil
    var eppWaiting: Int? = nil
}

/// The root process's state, published in the kext ("cpu-status").
struct CPUStatus: Codable, Equatable {
    var daemonVersion: String
    var pid: Int32
    /// ok, starting, noKext, noSMCAMD, oldKext, noAccess
    var state: String
    var message: String?
    var kextVersion: String?
    var caps: CPUCaps?
    var live: CPULive?
    var selection: CPUSelection?
    var manualEPP: Int?
    /// nil, "lowPowerMode" or "performanceMode"
    var held: String?
    var profiles: [CPUProfile]
    var pauseIdleInLPM: Bool
    /// CPU load (%) under which the processor counts as idle (8 unless changed)
    var idleThreshold: Int
    var idleRangeMHz: [Int]?
    var boostRangeMHz: [Int]?
    var failures: [String]
    /// CPU load (%) over which a reading counts as busy (85 unless changed)
    var loadThreshold: Int? = nil
    /// The master switch: off, no profile's idle clock limit is used
    var idleLimitsEnabled: Bool? = nil
    var check: CPUCheck? = nil
}

/// The profile export format (the same as RyzenStatus', so files go both ways).
struct CPUProfileFile: Codable {
    static let format = "RyzenStatus Power Profiles"
    var format: String
    var version: Int
    var profiles: [CPUProfile]
}

enum CPULimits {
    static let minKextVersion = "3.46.0"
    static let releasesURL = "https://github.com/DrogaBox/ryzenstatus-utils/releases"
    /// This laptop's safe ranges (the firmware's own peak is 65 W)
    static let pptW = 5...65
    static let chtcC = 40...95
    static let boostFallbackMHz = 1000...4400
    static let idleThreshold = 1...99            // RyzenStatus' slider range
    static let defaultIdleThreshold = 8
    static let loadThreshold = 1...99
    static let defaultLoadThreshold = 85
    static let maxNameLength = 64
    static let maxProfiles = 50

    /// "3.46.0" >= "3.46.0"
    static func versionAtLeast(_ v: String, _ min: String) -> Bool {
        let a = v.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        let b = min.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return true
    }
}

enum CPUText {
    static let eppChoices: [(value: Int, name: String)] = [
        (0, "Performance"), (85, "Balanced Perf"), (170, "Balanced Power"), (255, "Power Save")
    ]

    /// The nearest of the four EPP choices (the same steps as RyzenStatus).
    static func snapEPP(_ e: Int) -> Int {
        if e < 42 { return 0 }
        if e < 127 { return 85 }
        if e < 212 { return 170 }
        return 255
    }

    static func eppName(_ e: Int) -> String {
        let s = snapEPP(e)
        return eppChoices.first { $0.value == s }?.name ?? "\(e)"
    }

    /// "PPT 40 W · CC6 · Boost off · EPP Balanced Power · Idle ≤ 600 MHz".
    /// With caps, only what this processor applies is listed.
    static func summary(_ p: CPUProfile, caps: CPUCaps? = nil) -> String {
        var parts: [String] = []
        if let w = p.pptW, caps?.ppt ?? true { parts.append("PPT \(w) W") }
        if let c = p.c6Idle, caps?.c6 ?? true { parts.append(c ? "CC6" : "CC6 off") }
        if let b = p.cpb, caps?.cpb ?? true { parts.append(b ? "Boost on" : "Boost off") }
        if let t = p.chtcC, caps?.chtc ?? true { parts.append("\(t) °C") }
        if let m = p.boostLimitMHz, caps?.boostLimit ?? true { parts.append("≤ \(m) MHz") }
        if let e = p.epp, caps?.epp ?? true { parts.append("EPP \(eppName(e))") }
        if let i = p.idleClockLimitMHz, i > 0, caps?.idleLimit ?? true { parts.append("Idle ≤ \(i) MHz") }
        return parts.isEmpty ? "Changes nothing" : parts.joined(separator: " · ")
    }
}
