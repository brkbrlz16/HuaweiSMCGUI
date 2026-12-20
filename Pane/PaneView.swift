// HuaweiSMC settings pane: the view.
//
// Laid out like System Settings' own pages (see SettingsStyle.swift). Every
// row is always present, so the page keeps the same height and the size
// reported to System Settings stays right.

import SwiftUI
import AppKit

struct PaneView: View {
    @ObservedObject var model: PaneModel

    @State private var limitDraft: Double = 80
    @State private var confirmLimit = false
    @State private var showBatteryInfo = false
    @State private var confirmUninstall = false
    @State private var showCPUTuning = false

    init(model: PaneModel) {
        _model = ObservedObject(wrappedValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
            header
            if model.kextLoaded {
                powerSection
                chargingSection
                healthSection
                thermalSection
                keyboardSection
                aboutSection
            } else {
                missingKextSection
            }
            helpRow
        }
        // like Apple's panes, the groups start right under the title bar
        .padding(.horizontal, SettingsMetrics.pageInset)
        .padding(.bottom, SettingsMetrics.pageInset)
        .frame(width: SettingsMetrics.paneWidth, alignment: .topLeading)
        .onAppear { syncDraft() }
        .onChange(of: model.customLimit) { _ in syncDraft() }
        .alert("Use a custom charge limit?", isPresented: $confirmLimit) {
            Button("Turn On") { model.setChargeLimit(Int(limitDraft)) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
        .alert("Couldn't Change the Setting", isPresented: Binding(
            get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.lastError ?? "")
        }
        .sheet(isPresented: $showBatteryInfo) {
            BatteryInfoSheet(model: model, isPresented: $showBatteryInfo)
        }
        .sheet(isPresented: $showCPUTuning) {
            CPUTuningSheet(model: model, isPresented: $showCPUTuning)
        }
    }

    // MARK: Header

    private var header: some View {
        SettingsGroup {
            HStack(spacing: 14) {
                Image(nsImage: NSImage(named: NSImage.computerName) ?? NSImage())
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Huawei MateBook 16")
                        .font(.system(size: 15, weight: .semibold))
                    Text(model.cpuName)
                        .foregroundStyle(.secondary)
                    Text(model.kextLoaded ? "HuaweiSMC \(model.kextVersion)" : "HuaweiSMC kext not loaded")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    // MARK: Power

    private var batterySymbol: String {
        if model.isCharging { return "battery.100percent.bolt" }
        switch model.percent ?? 100 {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private var batteryState: String {
        if !model.onAC { return "On Battery" }
        if model.isCharging { return "Charging" }
        if model.isCharged { return "Fully Charged" }
        return "Not Charging"
    }

    private var powerSection: some View {
        SettingsGroup(header: "Power",
                      footer: "Performance mode lets the processor use up to 54 W while your Mac is plugged in. It turns off when your Mac sleeps or restarts, and needs at least 20% battery. You can also press Fn-P.") {
            SettingsRow(title: "Battery") {
                HStack(spacing: 6) {
                    Text(batteryState).foregroundColor(.secondary)
                    Text(model.percent.map { "\($0)%" } ?? "–").monospacedDigit().foregroundColor(.secondary)
                    Image(systemName: batterySymbol)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(model.isCharging ? Color.green : Color.secondary)
                }
            }
            SettingsDivider()
            SettingsRow("Power Source", value: model.onAC ? chargerText : "Battery")
            SettingsDivider()
            SettingsRow("Power Use", value: model.batteryDrawWatts.map { Fmt.watts($0) } ?? "Supplied by the charger")
            SettingsDivider()
            SettingsRow(title: "Performance Mode", subtitle: perfSubtitle) {
                Toggle("", isOn: Binding(get: { model.perfOn }, set: { model.setPerf($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)                 // System Settings' own switch size
                    .disabled(!model.perfAllowed && !model.perfOn)
            }
            SettingsDivider()
            SettingsRow("Processor Power Limits", value: model.limits.map { limitsText($0) } ?? "–",
                        subtitle: limitsSubtitle)
            SettingsDivider()
            CPUTuningRow(model: model, showSheet: $showCPUTuning)
        }
    }

    /// The firmware's limits are the row's value; this line says what CPU
    /// tuning does on top of them. Always one line, so the page keeps its height.
    private var limitsSubtitle: String {
        if model.perfOn { return "Set by Huawei's firmware (Performance Mode)" }
        if model.cpuReady, let st = model.cpu {
            if st.held == "lowPowerMode" { return "Set by Huawei's firmware; CPU Tuning is held in Low Power Mode" }
            if let w = model.cpuActiveProfile?.pptW { return "CPU Tuning: \(w) W" }
        }
        return "Set by Huawei's firmware"
    }

    private var chargerText: String {
        var parts: [String] = []
        if let w = model.chargerWatts { parts.append("\(w) W USB-C Charger") } else { parts.append("USB-C Charger") }
        if let port = model.chargerPort { parts.append("\(port.capitalized) Port") }
        return parts.joined(separator: ", ")
    }

    private var perfSubtitle: String {
        if model.perfOn { return "Up to 54 W, louder fans" }
        if !model.onAC { return "Available when connected to power" }
        if (model.percent ?? 100) < 20 { return "Available at 20% battery or more" }
        return "Balanced, up to 45 W"
    }

    private func limitsText(_ l: [String: Any]) -> String {
        func v(_ k: String) -> Int? { (l[k] as? NSNumber)?.intValue }
        guard let stapm = v("stapm") else { return "–" }
        if let fast = v("fast") { return "\(stapm) W sustained, \(fast) W peak" }
        return "\(stapm) W"
    }

    // MARK: Charging

    private var confirmMessage: String {
        var s = "HuaweiSMC will stop charging at \(Int(limitDraft))% and override macOS battery management until you turn this off. The limit stays on after sleep and restart."
        if let held = model.macOSHoldingAt {
            s += "\n\nmacOS is currently holding your battery at \(held)%."
        }
        return s
    }

    // What macOS last asked the VirtualSMC fork for. The pane can't see whether
    // macOS's own switch in Battery settings is on, only what macOS requested.
    private var macOSStatus: String {
        if model.customLimit > 0 { return "Overridden by Custom Limit" }
        if model.macOSLimit == nil { return "Status Unavailable" }
        if !model.macOSLimitSupported { return "Not Supported by Battery Driver" }
        if let held = model.macOSHoldingAt { return "Holding Charge at \(held)%" }
        return "Not Limiting"
    }

    private var chargingSection: some View {
        let on = model.customLimit > 0
        return SettingsGroup(header: "Charging", footer: chargingFooter) {
            SettingsRow("macOS Battery Management", value: macOSStatus)
            SettingsDivider()
            SettingsRow(title: "Custom Charge Limit", subtitle: "Overrides macOS battery management") {
                Toggle("", isOn: Binding(
                    get: { on },
                    set: { newValue in
                        if newValue { confirmLimit = true } else { model.setChargeLimit(0) }
                    }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)                 // System Settings' own switch size
            }
            SettingsDivider()
            SettingsRow(title: "Charge Limit") {
                HStack(spacing: 10) {
                    Slider(value: $limitDraft, in: 50...100, step: 5, onEditingChanged: { editing in
                        // apply on release only: every change is an NVRAM write
                        if !editing && on && Int(limitDraft) != model.customLimit {
                            model.setChargeLimit(Int(limitDraft))
                        }
                    })
                    .frame(width: 200)
                    Text("\(Int(limitDraft))%")
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
                .disabled(!on)
            }
            SettingsDivider()
            SettingsRow(title: "Charge to Full Once", subtitle: fullChargeSubtitle) {
                Button(model.fullCharging ? "Stop" : "Charge Now") {
                    model.chargeToFull(!model.fullCharging)
                }
                .disabled(!model.fullCharging &&
                          (!on || !model.onAC || model.customLimit >= 100 || !model.fullChargeSupported))
            }
            SettingsDivider()
            SettingsRow(title: "Charging Sound", subtitle: chimeSubtitle) {
                Toggle("", isOn: Binding(get: { model.chimeSupported && model.chimeEnabled }, set: { model.setChime($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(!model.chimeSupported || !model.helperRunning)
            }
        }
    }

    private var chimeSubtitle: String {
        if !model.chimeSupported { return "Needs HuaweiSMC kext 0.4.10 or later" }
        if !model.helperRunning { return "Needs the HuaweiSMC helper" }
        return "Play a sound when you connect power"
    }

    private func openHelp() {
        if let url = URL(string: "https://github.com/brkbrlz16/HuaweiSMCGUI#readme") {
            NSWorkspace.shared.open(url)
        }
    }

    /// The round "?" button at the bottom right, as on Apple's settings pages.
    private var helpRow: some View {
        HStack {
            Spacer()
            if #available(macOS 14.0, *) {
                HelpLink { openHelp() }
            } else {
                Button(action: openHelp) { Image(systemName: "questionmark") }
                    .buttonStyle(.bordered)
                    .clipShape(Circle())
            }
        }
    }

    private var fullChargeSubtitle: String {
        if !model.fullChargeSupported { return "Needs HuaweiSMC kext 0.4.7 or later" }
        if model.fullCharging { return "Charging to 100%. The limit turns back on when full or unplugged." }
        if model.customLimit == 0 { return "Available when a custom limit is on" }
        if model.customLimit >= 100 { return "The limit is already 100%" }
        if !model.onAC { return "Connect to power to charge to full" }
        return "Charges to 100%, then the limit turns back on"
    }

    private var chargingFooter: String {
        let limit = model.customLimit
        guard limit > 0 else {
            return "macOS manages charging. A custom limit is only needed if you want your battery held at a fixed level. Choose the limit, then turn it on."
        }
        let resume = "Charging stops at \(limit)% and resumes below \(limit - 5)%."
        if model.limitStore.contains("failed") {
            return resume + " NVRAM isn't available, so the HuaweiSMC helper applies the limit again when you log in."
        }
        return resume + " The limit is saved in NVRAM and applies from startup, before you log in."
    }

    private func syncDraft() {
        if model.customLimit >= 50 { limitDraft = Double(model.customLimit) }
    }

    // MARK: Battery Health

    private var healthSection: some View {
        SettingsGroup(header: "Battery Health", footer: healthFooter) {
            SettingsRow(title: "Maximum Capacity") {
                HStack(spacing: 8) {
                    Text(model.details.flatMap { ($0["health-pct"] as? NSNumber)?.intValue }.map { "\($0)%" } ?? "–")
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                    Button {
                        showBatteryInfo = true
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Battery Information")
                }
            }
            SettingsDivider()
            SettingsRow("Cycle Count",
                        value: model.details.flatMap { ($0["cycles"] as? NSNumber)?.intValue }.map { Fmt.int($0) } ?? "–")
        }
    }

    private var healthFooter: String {
        guard let d = model.details,
              let design = (d["design-mah"] as? NSNumber)?.intValue else { return "" }
        var s = "Measured against the battery's design capacity of \(Fmt.int(design)) mAh."
        if let fw = (d["health-fw"] as? NSNumber)?.intValue { s += " Huawei's own estimate is \(fw)%." }
        return s
    }

    // MARK: Temperatures and fans

    private var thermalSection: some View {
        let t = model.temperatures
        return SettingsGroup(header: "Temperatures and Fans") {
            Group {
                SettingsRow("Processor", value: Fmt.temp(t["cpu"]))
                SettingsDivider()
                SettingsRow("Memory", value: Fmt.temp(t["ddr"]))
                SettingsDivider()
                SettingsRow("Mainboard", value: Fmt.temp(t["mainboard"]))
                SettingsDivider()
                SettingsRow("Battery", value: Fmt.temp(t["battery"]))
            }
            SettingsDivider()
            Group {
                SettingsRow("Left Fan", value: Fmt.rpm(model.k("fan-left-rpm")))
                SettingsDivider()
                SettingsRow("Right Fan", value: Fmt.rpm(model.k("fan-right-rpm")))
            }
        }
    }

    // MARK: Keyboard

    private let timeouts = [5, 10, 15, 30, 60, 300, 0]

    private var backlightLevel: String {
        switch model.k("kbd-backlight-level") {
        case 0: return "Off"
        case 1: return "Low"
        case 2: return "High"
        default: return "–"
        }
    }

    private var keyboardSection: some View {
        SettingsGroup(header: "Keyboard",
                      footer: "Keep Fn Key Priority on Functions for the macOS setting “Use F1, F2, etc. keys as standard function keys” to work as labelled. Press the Huawei key (F10) to open these settings.") {
            SettingsRow("Keyboard Backlight", value: backlightLevel, subtitle: "Change it with F3")
            SettingsDivider()
            SettingsRow(title: "Turn keyboard backlight off after inactivity") {
                Picker("", selection: Binding(get: { model.backlightTimeout }, set: { model.setBacklightTimeout($0) })) {
                    ForEach(timeouts, id: \.self) { Text(Fmt.timeout($0)).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            SettingsDivider()
            SettingsRow(title: "Fn Key Priority", subtitle: "Shared with Huawei PC Manager in Windows") {
                Picker("", selection: Binding(get: { model.fnHotkeys }, set: { model.setFnHotkeys($0) })) {
                    Text("Functions").tag(false)
                    Text("Hotkeys").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            SettingsDivider()
            SettingsRow(title: "Show On-Screen Indicators", subtitle: hudSubtitle) {
                Toggle("", isOn: Binding(get: { model.hudSupported && model.hudEnabled }, set: { model.setHUD($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(!model.hudSupported || !model.helperRunning)
            }
        }
    }

    private var hudSubtitle: String {
        if !model.hudSupported { return "Needs HuaweiSMC kext 0.4.9 or later" }
        if !model.helperRunning { return "Needs the HuaweiSMC helper" }
        return model.hudEnabled ? "Keyboard brightness, microphone, airplane and performance mode"
                                : "Off: notifications for microphone, airplane and performance mode"
    }

    // MARK: About

    private var aboutSection: some View {
        SettingsGroup(header: "About",
                      footer: model.helperRunning ? nil : "The helper handles the Fn keys for microphone and airplane mode, notifications and the Huawei key. Reinstall HuaweiSMC.pkg to start it again.") {
            SettingsRow(title: "HuaweiSMC Helper") {
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.helperRunning ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(model.helperRunning ? "Running" : "Not Running").foregroundColor(.secondary)
                }
            }
            SettingsDivider()
            SettingsRow("Kext", value: model.kextVersion)
            SettingsDivider()
            SettingsRow("Settings", value: PANE_VERSION)
            SettingsDivider()
            SettingsRow(title: "Uninstall HuaweiSMC",
                        subtitle: "Removes the settings and helper. The kext stays in your EFI.") {
                Button("Uninstall…") { confirmUninstall = true }
                    .disabled(!model.helperRunning || !model.fullChargeSupported)
            }
        }
        .alert("Uninstall HuaweiSMC?", isPresented: $confirmUninstall) {
            Button("Uninstall", role: .destructive) { model.requestUninstall() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the HuaweiSMC settings, the helper and the hwsmc command, and turns your custom charge limit off. You'll be asked for an administrator password, then System Settings quits.\n\nThe HuaweiSMC kext stays in your EFI folder. To remove it, delete it there and from your OpenCore config, then restart.")
        }
    }

    private var missingKextSection: some View {
        SettingsGroup(footer: "Add HuaweiSMC.kext to your OpenCore EFI (Kernel → Add, after Lilu and VirtualSMC), then restart your Mac.") {
            SettingsRow(title: "The HuaweiSMC kext isn't loaded") {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
            }
        }
    }
}

// MARK: - Battery information sheet (like the ⓘ sheets in System Settings)

struct BatteryInfoSheet: View {
    @ObservedObject var model: PaneModel
    @Binding var isPresented: Bool

    private func d(_ k: String) -> Int? { (model.details?[k] as? NSNumber)?.intValue }
    private func mah(_ k: String) -> String { d(k).map { "\(Fmt.int($0)) mAh" } ?? "–" }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "battery.100percent")
                            .font(.system(size: 34))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Battery Information").font(.headline)
                            Text(model.details?["name"] as? String ?? "Internal Battery")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                Section("Capacity") {
                    LabeledContent("Maximum Capacity") { Text(d("health-pct").map { "\($0)%" } ?? "–") }
                    LabeledContent("Full Charge Capacity") { Text(mah("full-charge-mah")) }
                    LabeledContent("Design Capacity") { Text(mah("design-mah")) }
                    LabeledContent("Remaining Charge") { Text(mah("remaining-mah")) }
                    LabeledContent("Charge Level (EC)") { Text(model.ecChargeLevel.map { "\($0)%" } ?? "–") }
                    LabeledContent("Huawei Health Estimate") { Text(d("health-fw").map { "\($0)%" } ?? "–") }
                    LabeledContent("Cycle Count") { Text(d("cycles").map { Fmt.int($0) } ?? "–") }
                }
                Section("Cells") {
                    let cells = (model.details?["cells-mv"] as? [NSNumber])?.map { $0.intValue } ?? []
                    ForEach(Array(cells.enumerated()), id: \.offset) { item in
                        LabeledContent("Cell \(item.offset + 1)") {
                            Text(String(format: "%.3f V", Double(item.element) / 1000)).monospacedDigit()
                        }
                    }
                    if let mv = (model.power?["battery-mv"] as? NSNumber)?.intValue {
                        LabeledContent("Pack Voltage") { Text(String(format: "%.2f V", Double(mv) / 1000)).monospacedDigit() }
                    }
                    LabeledContent("Temperature") { Text(Fmt.temp(model.temperatures["battery"])) }
                }
                Section("Model") {
                    LabeledContent("Device Name") { Text(model.details?["name"] as? String ?? "–") }
                    LabeledContent("Manufacturer") { Text(model.battery?["Manufacturer"] as? String ?? "–") }
                    LabeledContent("Serial Number") { Text(d("serial").map { "\($0)" } ?? "–") }
                    LabeledContent("Manufactured") { Text(Fmt.date(model.details?["manufactured"] as? String)) }
                    LabeledContent("Design Voltage") { Text(d("design-mv").map { String(format: "%.2f V", Double($0) / 1000) } ?? "–") }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { isPresented = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 460, height: 560)
        .onAppear { model.refresh(details: true) }
    }
}
