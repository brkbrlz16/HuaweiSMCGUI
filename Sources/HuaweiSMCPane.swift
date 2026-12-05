// HuaweiSMC preference pane — loading test (0.1)
//
// Real values: fans, temperatures, battery power, charger (read from the
// HuaweiSMCWMI service in the IORegistry, read-only).
// Everything else is a placeholder: the controls are not connected yet.
//
// The pane also tests whether System Settings' pane host may send a refresh
// request to the kext (IORegistryEntrySetCFProperty). The result is shown at
// the bottom of the Status tab; a later version needs to know this.

import Cocoa
import PreferencePanes
import IOKit

@objc(HuaweiSMCPane)
final class HuaweiSMCPane: NSPreferencePane {

    // Status values (real)
    private let fanLeft    = HuaweiSMCPane.value()
    private let fanRight   = HuaweiSMCPane.value()
    private let cpuTemp    = HuaweiSMCPane.value()
    private let ddrTemp    = HuaweiSMCPane.value()
    private let boardTemp  = HuaweiSMCPane.value()
    private let batPower   = HuaweiSMCPane.value()
    private let charger    = HuaweiSMCPane.value()
    private let perfMode   = HuaweiSMCPane.value()
    private let footer     = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var rootView: NSView?        // keep a strong reference to the main view

    // MARK: - Pane lifecycle

    override func loadMainView() -> NSView {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 668, height: 500))

        let tabs = NSTabView(frame: root.bounds.insetBy(dx: 16, dy: 16))
        tabs.autoresizingMask = [.width, .height]
        tabs.addTabViewItem(item("Status", statusView()))
        tabs.addTabViewItem(item("Battery", batteryView()))
        tabs.addTabViewItem(item("Controls", controlsView()))
        tabs.addTabViewItem(item("About", aboutView()))
        root.addSubview(tabs)

        rootView = root
        mainView = root
        return root
    }

    override func didSelect() {
        let ok = requestRefresh()
        footer.stringValue = ok
            ? "Live refresh from System Settings: allowed"
            : "Live refresh from System Settings: blocked (values update every 5 s with Diagnostics on)"
        update()
        timer = Timer.scheduledTimer(timeInterval: 2, target: self, selector: #selector(tick),
                                     userInfo: nil, repeats: true)
    }

    override func didUnselect() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func tick() { update() }

    // MARK: - Reading the kext

    private func service() -> io_service_t {
        IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("HuaweiSMCWMI"))
    }

    private func readProps() -> [String: Any]? {
        let svc = service()
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return nil }
        return dict
    }

    /// Asks the kext for a fresh snapshot (the same request `hwsmc status` sends).
    private func requestRefresh() -> Bool {
        let svc = service()
        guard svc != 0 else { return false }
        defer { IOObjectRelease(svc) }
        return IORegistryEntrySetCFProperty(svc, "HWSMC-Refresh" as CFString, NSNumber(value: 1)) == KERN_SUCCESS
    }

    private func update() {
        guard let p = readProps() else {
            [fanLeft, fanRight, cpuTemp, ddrTemp, boardTemp, batPower, charger, perfMode].forEach {
                $0.stringValue = "HuaweiSMC kext not found"
            }
            return
        }
        func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue }

        fanLeft.stringValue  = int(p["fan-left-rpm"]).map { "\($0) rpm" } ?? "–"
        fanRight.stringValue = int(p["fan-right-rpm"]).map { "\($0) rpm" } ?? "–"

        let temps = p["temperatures-c"] as? [String: Any]
        cpuTemp.stringValue   = int(temps?["cpu"]).map { "\($0) °C" } ?? "–"
        ddrTemp.stringValue   = int(temps?["ddr"]).map { "\($0) °C" } ?? "–"
        boardTemp.stringValue = int(temps?["mainboard"]).map { "\($0) °C" } ?? "–"

        let power = p["power"] as? [String: Any]
        if let mw = int(power?["battery-mw"]) {
            if mw < 0 {
                batPower.stringValue = String(format: "%.1f W (discharging)", Double(-mw) / 1000)
            } else if mw > 0 {
                batPower.stringValue = String(format: "%.1f W (charging)", Double(mw) / 1000)
            } else {
                batPower.stringValue = "0 W (idle)"
            }
        } else {
            batPower.stringValue = "–"
        }

        let port = power?["charger-port"] as? String ?? "none"
        if port == "none" {
            charger.stringValue = "Not connected"
        } else {
            let w = int(p["charger-watts"]) ?? 0
            charger.stringValue = w > 0 ? "\(w) W, \(port) port" : "Connected, \(port) port"
        }

        perfMode.stringValue = int(p["perf-mode"]) == 1 ? "Performance" : "Balanced"
    }

    // MARK: - Tabs

    private func item(_ title: String, _ view: NSView) -> NSTabViewItem {
        let i = NSTabViewItem(identifier: title)
        i.label = title
        i.view = view
        return i
    }

    private func statusView() -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: "laptopcomputer", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 40, weight: .regular)

        let grid = NSGridView(views: [
            [HuaweiSMCPane.label("Left fan"),     fanLeft],
            [HuaweiSMCPane.label("Right fan"),    fanRight],
            [HuaweiSMCPane.label("CPU"),          cpuTemp],
            [HuaweiSMCPane.label("Memory"),       ddrTemp],
            [HuaweiSMCPane.label("Mainboard"),    boardTemp],
            [HuaweiSMCPane.label("Battery power"), batPower],
            [HuaweiSMCPane.label("Charger"),      charger],
            [HuaweiSMCPane.label("Mode"),         perfMode],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        grid.columnSpacing = 12

        footer.textColor = .secondaryLabelColor
        footer.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        return stack([icon, grid, footer])
    }

    private func batteryView() -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: "battery.75percent", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 40, weight: .regular)

        let health = NSLevelIndicator()
        health.levelIndicatorStyle = .continuousCapacity
        health.maxValue = 100
        health.doubleValue = 72
        health.widthAnchor.constraint(equalToConstant: 220).isActive = true

        let grid = NSGridView(views: [
            [HuaweiSMCPane.label("Maximum capacity"), health],
            [HuaweiSMCPane.label("Cycle count"),      HuaweiSMCPane.placeholder("Placeholder")],
            [HuaweiSMCPane.label("Cell voltages"),    HuaweiSMCPane.placeholder("Placeholder")],
            [HuaweiSMCPane.label("Manufactured"),     HuaweiSMCPane.placeholder("Placeholder")],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        grid.columnSpacing = 12
        return stack([icon, grid, HuaweiSMCPane.note("Preview: battery details are placeholders in this test.")])
    }

    private func controlsView() -> NSView {
        let perf = NSButton(checkboxWithTitle: "Performance mode (up to 54 W on AC)", target: nil, action: nil)

        let fnPriority = NSSegmentedControl(labels: ["Functions", "Hotkeys"], trackingMode: .selectOne, target: nil, action: nil)
        fnPriority.selectedSegment = 0

        let backlight = NSPopUpButton(frame: .zero, pullsDown: false)
        backlight.addItems(withTitles: ["5 seconds", "10 seconds", "15 seconds", "30 seconds", "1 minute", "5 minutes", "Never"])
        backlight.selectItem(withTitle: "30 seconds")

        let limit = NSSlider(value: 80, minValue: 50, maxValue: 100, target: nil, action: nil)
        limit.numberOfTickMarks = 11
        limit.allowsTickMarkValuesOnly = true
        limit.widthAnchor.constraint(equalToConstant: 220).isActive = true

        let enforce = NSButton(checkboxWithTitle: "Enforce charge limit (overrides macOS)", target: nil, action: nil)

        let grid = NSGridView(views: [
            [HuaweiSMCPane.label("Performance"),         perf],
            [HuaweiSMCPane.label("Fn key priority"),     fnPriority],
            [HuaweiSMCPane.label("Keyboard backlight off after"), backlight],
            [HuaweiSMCPane.label("Charge limit"),        limit],
            [NSGridCell.emptyContentView,                enforce],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 10
        grid.columnSpacing = 12

        for v in [perf, fnPriority, backlight, limit, enforce] as [NSControl] { v.isEnabled = false }

        return stack([grid, HuaweiSMCPane.note("Preview: these controls are not connected yet.")])
    }

    private func aboutView() -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: "cpu", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 40, weight: .regular)
        let title = NSTextField(labelWithString: "HuaweiSMC")
        title.font = .boldSystemFont(ofSize: 15)
        let version = NSTextField(labelWithString: "Preference pane loading test 0.1")
        version.textColor = .secondaryLabelColor
        return stack([icon, title, version])
    }

    // MARK: - Small helpers

    private func stack(_ views: [NSView]) -> NSView {
        let container = NSView()
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = .centerX
        s.spacing = 16
        s.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: container.topAnchor, constant: 20),
            s.centerXAnchor.constraint(equalTo: container.centerXAnchor),
        ])
        return container
    }

    private static func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.textColor = .secondaryLabelColor
        return l
    }

    private static func value() -> NSTextField {
        let v = NSTextField(labelWithString: "–")
        v.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        return v
    }

    private static func placeholder(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.textColor = .tertiaryLabelColor
        return l
    }

    private static func note(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.textColor = .secondaryLabelColor
        l.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return l
    }
}
