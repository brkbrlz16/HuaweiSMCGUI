// HuaweiSMC settings pane: CPU tuning (AMDRyzenCPUPowerManagement).
//
// The row under Processor Power Limits, the CPU Tuning sheet (energy
// profile, presets, the profile recommended for this laptop, custom
// profiles) and the profile editor. Every change is a request to the
// hwsmc-cpud root process, through the HuaweiSMC kext; the sheet shows the
// state that process publishes.

import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum CPUTuningText {
    /// One line: what CPU tuning is doing now.
    static func inForce(_ model: PaneModel) -> String {
        guard let st = model.cpu else { return "Starting…" }
        if st.held == "lowPowerMode" { return "Held while Low Power Mode is on" }
        if st.held == "performanceMode" { return "Set aside while Performance Mode is on" }
        if let p = model.cpuActiveProfile {
            if let e = st.manualEPP { return "\(p.name), Energy Profile \(CPUText.eppName(e))" }
            return p.name
        }
        if let e = st.manualEPP { return "Energy Profile \(CPUText.eppName(e))" }
        return "Not in use"
    }
}

/// The row in the Power group.
struct CPUTuningRow: View {
    @ObservedObject var model: PaneModel
    @Binding var showSheet: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("CPU Tuning")
                subtitle
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Options…") { showSheet = true }
                .disabled(!model.cpuReady)
        }
        .padding(.horizontal, SettingsMetrics.rowInsetH)
        .padding(.vertical, SettingsMetrics.rowInsetV)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
    }

    @ViewBuilder private var subtitle: some View {
        if !model.cpuRelaySupported {
            Text("Needs HuaweiSMC kext 0.5.1 or later")
        } else if !model.cpuDaemonRunning {
            Text("The CPU tuning service isn't running. Reinstall HuaweiSMC.pkg.")
        } else if model.cpuNeedsKexts {
            // built as a String first, so the link is parsed as Markdown
            let text: String = "Needs AMDRyzenCPUPowerManagement and SMCAMDProcessor " + CPULimits.minKextVersion
                + " or later, installed together from the same release: [DrogaBox's releases page]("
                + CPULimits.releasesURL + ")"
            Text(LocalizedStringKey(text))
        } else if let st = model.cpu, st.state != "ok" {
            Text(st.message ?? "Starting…")
        } else {
            Text(CPUTuningText.inForce(model))
        }
    }
}

// MARK: - The sheet

struct CPUTuningSheet: View {
    @ObservedObject var model: PaneModel
    @Binding var isPresented: Bool

    struct EditTarget: Identifiable {
        let id = UUID()
        var profile: CPUProfile
        var oldName: String?
    }

    @State private var editing: EditTarget?
    @State private var confirmDelete: String?
    @State private var notice: String?
    @State private var idleDrag: Double?         // while a slider is dragged
    @State private var busyDrag: Double?

    private var st: CPUStatus? { model.cpu }
    private var profiles: [CPUProfile] { st?.profiles ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                statusSection
                energySection
                presetsSection
                customSection
                nowSection
                optionsSection
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { isPresented = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 560, height: 600)
        .onAppear { model.sendCPU(CPURequest(op: "refresh")) }
        .sheet(item: $editing) { t in
            CPUProfileEditor(model: model, profile: t.profile, oldName: t.oldName) { editing = nil }
        }
        .alert("Delete “\(confirmDelete ?? "")”?", isPresented: Binding(
            get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let n = confirmDelete { model.sendCPU(CPURequest(op: "delete", name: n)) }
                confirmDelete = nil
            }
            Button("Cancel", role: .cancel) { confirmDelete = nil }
        } message: {
            Text("If it's in use, the settings it applied stay until you choose another profile or restart.")
        }
        .alert("Profiles", isPresented: Binding(
            get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    // MARK: Status

    private var statusSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "cpu")
                    .font(.system(size: 30))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("CPU Tuning").font(.headline)
                    Text(CPUTuningText.inForce(model)).foregroundStyle(.secondary)
                }
                Spacer()
                if st?.selection != nil || st?.manualEPP != nil {
                    Button("Stop Applying") { model.sendCPU(CPURequest(op: "stop")) }
                        .help("Stops applying profiles. What was applied stays until you restart.")
                }
            }
            .padding(.vertical, 2)
            if let f = st?.failures, !f.isEmpty {
                Label(f.joined(separator: "\n"), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: Energy profile

    private var eppBinding: Binding<Int> {
        // while heat holds EPP at Power Save, show the choice that comes back
        Binding(get: { CPUText.snapEPP(st?.manualEPP ?? st?.check?.eppWaiting ?? st?.live?.epp ?? 170) },
                set: { model.sendCPU(CPURequest(op: "epp", epp: $0)) })
    }

    private var energySection: some View {
        Section {
            Picker("Energy Profile", selection: eppBinding) {
                ForEach(CPUText.eppChoices.indices, id: \.self) { i in
                    Text(CPUText.eppChoices[i].name).tag(CPUText.eppChoices[i].value)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .disabled(!(st?.caps?.epp ?? false))
        } header: {
            Text("Energy Profile")
        } footer: {
            Text("Sets the energy preference on its own. Applying a preset or profile replaces it.")
        }
    }

    // MARK: Presets

    private func isActive(_ kind: String, _ name: String) -> Bool {
        st?.selection?.kind == kind && st?.selection?.name == name
    }

    private func apply(_ kind: String, _ name: String) {
        model.sendCPU(CPURequest(op: "apply", kind: kind, name: name))
    }

    private func color(_ p: CPUPreset) -> Color {
        switch p {
        case .eco: return .green
        case .balance: return .blue
        case .performance: return .orange
        case .extreme: return .red
        }
    }

    /// A copy of a preset as a new custom profile, without what this processor can't apply.
    private func customize(_ profile: CPUProfile) {
        guard profiles.count < CPULimits.maxProfiles else {
            notice = "HuaweiSMC keeps up to \(CPULimits.maxProfiles) custom profiles. Delete some first."
            return
        }
        var q = profile
        q.name = uniqueName("\(profile.name) (custom)")
        if let caps = st?.caps {
            if !caps.chtc { q.chtcC = nil }
            if !caps.boostLimit { q.boostLimitMHz = nil }
            if !caps.ppt { q.pptW = nil }
            if !caps.epp { q.epp = nil }
            if !caps.idleLimit { q.idleClockLimitMHz = nil }
        }
        editing = EditTarget(profile: q, oldName: nil)
    }

    private func card(_ title: String, symbol: String, color: Color, profile: CPUProfile,
                      active: Bool, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(color)
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                if active {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            Text(CPUText.summary(profile, caps: st?.caps))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Customize…") { customize(profile) }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                    .help("Opens a copy of this preset as a new custom profile")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(active ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: active ? 1.5 : 0.5))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Apply", action)
    }

    private var presetsSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(CPUPreset.allCases) { p in
                    card(p.rawValue, symbol: p.symbol, color: color(p), profile: p.profile,
                         active: isActive("preset", p.rawValue)) { apply("preset", p.rawValue) }
                }
            }
            card(CPURecommended.name, symbol: "star.fill", color: .purple, profile: CPURecommended.profile,
                 active: isActive("recommended", CPURecommended.name)) { apply("recommended", CPURecommended.name) }
        } header: {
            Text("Power Presets")
        } footer: {
            Text("Click a preset to apply it. Values for this laptop's Ryzen 7 5800H; anything a preset doesn't set stays as it is. Customize… makes an editable copy, for example to give Balance an idle clock limit.")
        }
    }

    // MARK: Custom profiles

    private func uniqueName(_ base: String) -> String {
        var name = base
        var n = 2
        while profiles.contains(where: { $0.name == name }) { name = "\(base) \(n)"; n += 1 }
        return name
    }

    private var customSection: some View {
        Section {
            if profiles.isEmpty {
                Text("No custom profiles yet.").foregroundStyle(.secondary)
            }
            ForEach(profiles) { p in
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(p.name).fontWeight(.medium)
                            if isActive("custom", p.name) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            }
                        }
                        Text(CPUText.summary(p, caps: st?.caps))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("Apply") { apply("custom", p.name) }
                        .disabled(isActive("custom", p.name))
                    Button("Edit") { editing = EditTarget(profile: p, oldName: p.name) }
                    Button { confirmDelete = p.name } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Delete")
                }
            }
            HStack {
                Button("New Profile") {
                    let live = st?.live
                    editing = EditTarget(profile: CPUProfile(name: uniqueName("New Profile"),
                                                             c6Idle: live?.c6 ?? true, cpb: live?.cpb ?? true,
                                                             epp: 170),
                                         oldName: nil)
                }
                .disabled(profiles.count >= CPULimits.maxProfiles)
                Button("Import…") { importProfiles() }
                Button("Export…") { exportProfiles() }
                    .disabled(profiles.isEmpty)
                Spacer()
            }
        } header: {
            Text("Custom Profiles")
        } footer: {
            Text("Your own combinations. A setting that's switched off isn't changed. Import reads profile files exported here, or by other apps that use the same format.")
        }
    }

    private func importProfiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a CPU profile file to import."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url) else { notice = "Couldn't read that file."; return }
        var list: [CPUProfile] = []
        if let f = try? JSONDecoder().decode(CPUProfileFile.self, from: data) {
            list = f.profiles
        } else if let a = try? JSONDecoder().decode([CPUProfile].self, from: data) {
            list = a
        }
        list = list.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !list.isEmpty else { notice = "This file has no profiles HuaweiSMC can read."; return }
        let new = Set(list.map(\.name)).subtracting(profiles.map(\.name)).count
        guard profiles.count + new <= CPULimits.maxProfiles else {
            notice = "HuaweiSMC keeps up to \(CPULimits.maxProfiles) custom profiles. Delete some first."
            return
        }
        // a few per request: each request is limited in size
        for start in stride(from: 0, to: list.count, by: 8) {
            model.sendCPU(CPURequest(op: "import", profiles: Array(list[start..<min(start + 8, list.count)])))
        }
        let s = list.count == 1 ? "" : "s"
        notice = "Imported \(list.count) profile\(s). A profile with the same name was replaced. Settings this laptop doesn't use (TDC, EDC, PBO scalar, Curve Optimizer, legacy LPM) are kept but not applied."
    }

    private func exportProfiles() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "HuaweiSMC CPU Profiles.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = CPUProfileFile(format: CPUProfileFile.format, version: 1, profiles: profiles)
        do {
            try enc.encode(file).write(to: url, options: .atomic)
        } catch {
            notice = "Couldn't save the file."
        }
    }

    // MARK: Now

    private func onOff(_ b: Bool?) -> String { b.map { $0 ? "On" : "Off" } ?? "–" }

    @ViewBuilder private var checkRows: some View {
        if let c = st?.check {
            if c.mismatches.isEmpty && c.eppHeldAtC == nil && !c.confirmed.isEmpty {
                Label("Confirmed by the CPU", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                    .help(c.confirmed.joined(separator: "\n"))
            }
            ForEach(c.mismatches, id: \.self) { m in
                Label(m, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let t = c.eppHeldAtC, let e = c.eppWaiting {
                Label("The CPU was at \(t) °C, so EPP is held at Power Save. \(CPUText.eppName(e)) (\(e)) comes back by itself once it cools below 85 °C.",
                      systemImage: "thermometer.medium")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let w = c.pmLimitsW, w.count == 3 {
                LabeledContent("Firmware power limits") { Text("STAPM \(w[0]) W · fast \(w[1]) W · slow \(w[2]) W") }
            } else if let n = c.pmNote {
                Text("Power limit not checked in the firmware: \(n).")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var nowSection: some View {
        let live = st?.live
        let caps = st?.caps
        let firmware = model.perfOn ? "Set by Huawei's firmware" : nil
        let unavailable = "Not available on this processor"
        return Section {
            checkRows
            if firmware == nil, let sent = live?.pptSentW, let pct = live?.firmwarePercent {
                LabeledContent("After-sleep compensation") {
                    Text("\(sent) W sent: the firmware holds fast and slow at \(pct)% until the next restart")
                        .multilineTextAlignment(.trailing)
                }
                .help("After sleep, Huawei's firmware keeps the fast and slow limits at a share of what's asked. HuaweiSMC asks for more so they land on your profile's limit. A restart clears it.")
            }
            LabeledContent("Energy preference") {
                Text(live?.epp.map { "\(CPUText.eppName($0)) (\($0)/255)" } ?? "–")
            }
            LabeledContent("CPPC") { Text(live?.cppcActive.map { $0 ? "Active" : "Off" } ?? "–") }
            LabeledContent("Boost") { Text(onOff(live?.cpb)) }
            LabeledContent("Deep idle (CC6)") { Text(onOff(live?.c6)) }
            LabeledContent("Power limit") {
                Text(firmware ?? live?.pptW.map { "\($0) W" } ?? "Firmware default")
            }
            LabeledContent("cHTC limit") {
                Text(caps?.chtc == false ? unavailable : live?.chtcC.map { "\($0) °C" } ?? "Firmware default")
            }
            LabeledContent("Maximum boost clock") {
                Text(caps?.boostLimit == false ? unavailable : live?.boostLimitMHz.map { "\($0) MHz" } ?? "No limit")
            }
            LabeledContent("AMDRyzenCPUPowerManagement") { Text(st?.kextVersion ?? "–") }
        } header: {
            Text("Now")
        } footer: {
            Text("After every apply, each value is read back from the CPU, and the power limit from the firmware's own table. Run hwsmc cpu in Terminal for power draw and clocks.")
        }
    }

    // MARK: Options

    /// A threshold slider, sent once when it's let go.
    private func thresholdSlider(_ title: String, stored: Int?, fallback: Int, range: ClosedRange<Int>,
                                 drag: Binding<Double?>, op: String, help: String) -> some View {
        let current = Double(stored ?? fallback)
        let shown = Int((drag.wrappedValue ?? current).rounded())
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: "\(shown)% CPU load").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { drag.wrappedValue ?? current }, set: { drag.wrappedValue = $0 }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: 1) { dragging in
                if !dragging, let t = drag.wrappedValue {
                    model.sendCPU(CPURequest(op: op, value: Int(t.rounded())))
                    // back to the stored value once it's in, unless it was moved again
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        if drag.wrappedValue == t { drag.wrappedValue = nil }
                    }
                }
            }
            Text(help)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var optionsSection: some View {
        let enabled = st?.idleLimitsEnabled ?? true
        return Section {
            Toggle("Use idle clock limits", isOn: Binding(
                get: { enabled },
                set: { model.sendCPU(CPURequest(op: "idleLimits", flag: $0)) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
            Group {
                thresholdSlider("Idle below", stored: st?.idleThreshold, fallback: CPULimits.defaultIdleThreshold,
                                range: CPULimits.idleThreshold, drag: $idleDrag, op: "idleThreshold",
                                help: "A reading counts as idle while the average CPU load is under this and the GPU under 30%. Default: \(CPULimits.defaultIdleThreshold)%.")
                thresholdSlider("Busy above", stored: st?.loadThreshold, fallback: CPULimits.defaultLoadThreshold,
                                range: CPULimits.loadThreshold, drag: $busyDrag, op: "loadThreshold",
                                help: "A reading counts as busy over this, or with the GPU over 60%. After busy work the limit can come back after a single idle reading; otherwise it waits for three in a row. Default: \(CPULimits.defaultLoadThreshold)%.")
                Toggle("Pause the idle clock limit in Low Power Mode", isOn: Binding(
                    get: { st?.pauseIdleInLPM ?? false },
                    set: { model.sendCPU(CPURequest(op: "pauseIdleInLPM", flag: $0)) }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
            .disabled(!enabled)
        } header: {
            Text("Idle Clock Limit")
        } footer: {
            Text("The load is read every 1.5 s (the GPU every 10 s). The limit applies once the readings have settled at idle and lifts at the first busier reading. Turned off, no profile's limit is used; each profile keeps its value. While Low Power Mode is on, nothing else is applied, and your profile comes back when it turns off. Performance Mode (Fn-P) sets profiles aside while it's on: boost on, no clock limits, Performance energy preference.")
        }
    }
}

// MARK: - Profile editor

struct CPUProfileEditor: View {
    @ObservedObject var model: PaneModel
    let oldName: String?
    let onClose: () -> Void
    @State private var p: CPUProfile

    init(model: PaneModel, profile: CPUProfile, oldName: String?, onClose: @escaping () -> Void) {
        _model = ObservedObject(wrappedValue: model)
        self.oldName = oldName
        self.onClose = onClose
        var q = profile
        // one switch each: these two are always set
        if q.c6Idle == nil { q.c6Idle = model.cpu?.live?.c6 ?? true }
        if q.cpb == nil { q.cpb = model.cpu?.live?.cpb ?? true }
        _p = State(initialValue: q)
    }

    private var caps: CPUCaps {
        model.cpu?.caps ?? CPUCaps(ppt: false, chtc: false, boostLimit: false, c6: false, cpb: false,
                                   epp: false, idleLimit: false)
    }

    private var boostRange: ClosedRange<Int> {
        if let r = model.cpu?.boostRangeMHz, r.count == 2, r[1] > r[0] { return r[0]...r[1] }
        return CPULimits.boostFallbackMHz
    }

    private var idleRange: ClosedRange<Int>? {
        guard let r = model.cpu?.idleRangeMHz, r.count == 2, r[1] > r[0] else { return nil }
        return r[0]...r[1]
    }

    private var trimmedName: String { p.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var nameProblem: String? {
        let n = trimmedName
        if n.isEmpty { return "Give the profile a name." }
        if n.count > CPULimits.maxNameLength { return "The name is too long." }
        if n == CPURecommended.name || CPUPreset(rawValue: n) != nil { return "A preset already uses this name." }
        if n != oldName && (model.cpu?.profiles.contains { $0.name == n } ?? false) {
            return "A profile with this name already exists."
        }
        return nil
    }

    private func clamped(_ v: Int, _ r: ClosedRange<Int>) -> Int { min(max(v, r.lowerBound), r.upperBound) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $p.name)
                }
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Deep idle (CC6)", isOn: Binding(get: { p.c6Idle ?? true }, set: { p.c6Idle = $0 }))
                            .toggleStyle(.switch).controlSize(.mini)
                        unavailableNote(caps.c6)
                    }
                    .disabled(!caps.c6)
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Core Performance Boost (CPB)", isOn: Binding(get: { p.cpb ?? true }, set: { p.cpb = $0 }))
                            .toggleStyle(.switch).controlSize(.mini)
                        unavailableNote(caps.cpb)
                    }
                    .disabled(!caps.cpb)
                    sliderRow("PPT — Package Power Limit", value: $p.pptW, range: CPULimits.pptW, step: 1,
                              unit: "W", defaultValue: 45, enabled: caps.ppt)
                    sliderRow("cHTC limit", value: $p.chtcC, range: CPULimits.chtcC, step: 1,
                              unit: "°C", defaultValue: 90, enabled: caps.chtc)
                    sliderRow("Maximum boost clock", value: $p.boostLimitMHz, range: boostRange, step: 25,
                              unit: "MHz", defaultValue: clamped(3800, boostRange), enabled: caps.boostLimit)
                    eppRow
                    if let r = idleRange {
                        sliderRow("Limit clock speed at idle", value: $p.idleClockLimitMHz, range: r, step: 25,
                                  unit: "MHz", defaultValue: clamped(1000, r), enabled: caps.idleLimit)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle("Limit clock speed at idle", isOn: .constant(false))
                                .toggleStyle(.switch).controlSize(.mini)
                            unavailableNote(false, "Not available: CPPC isn't active (it needs the -amdcppcactive boot argument)")
                        }
                        .disabled(true)
                    }
                } footer: {
                    Text("A setting that's switched off isn't changed. The idle clock limit caps the clock once the load has settled at idle (thresholds in CPU Tuning) and lifts at the first busier reading.")
                }
            }
            .formStyle(.grouped)
            HStack {
                if let problem = nameProblem {
                    Text(problem).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { onClose() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(nameProblem != nil)
            }
            .padding(16)
        }
        .frame(width: 500, height: 540)
    }

    private func sliderRow(_ title: String, value: Binding<Int?>, range: ClosedRange<Int>, step: Int,
                           unit: String, defaultValue: Int, enabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(title, isOn: Binding(get: { enabled && value.wrappedValue != nil },
                                        set: { value.wrappedValue = $0 ? defaultValue : nil }))
                .toggleStyle(.switch)
                .controlSize(.mini)
            unavailableNote(enabled)
            if enabled, let v = value.wrappedValue {
                HStack(spacing: 10) {
                    Slider(value: Binding(get: { Double(clamped(v, range)) },
                                          set: { value.wrappedValue = Int($0.rounded()) }),
                           in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step))
                    Text("\(v) \(unit)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 84, alignment: .trailing)
                }
            }
        }
        .disabled(!enabled)
    }

    @ViewBuilder
    private func unavailableNote(_ available: Bool, _ text: String = "Not available on this processor") -> some View {
        if !available {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var eppRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("EPP", isOn: Binding(get: { caps.epp && p.epp != nil }, set: { p.epp = $0 ? 170 : nil }))
                .toggleStyle(.switch)
                .controlSize(.mini)
            unavailableNote(caps.epp)
            if caps.epp, let e = p.epp {
                Picker("", selection: Binding(get: { CPUText.snapEPP(e) }, set: { p.epp = $0 })) {
                    ForEach(CPUText.eppChoices.indices, id: \.self) { i in
                        Text(CPUText.eppChoices[i].name).tag(CPUText.eppChoices[i].value)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
        }
        .disabled(!caps.epp)
    }

    private func save() {
        var q = p
        q.name = trimmedName
        model.sendCPU(CPURequest(op: "save", oldName: oldName, profile: q))
        onClose()
    }
}
