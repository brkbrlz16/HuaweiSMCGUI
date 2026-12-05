// HuaweiSMC settings pane for System Settings (principal class).
//
// System Settings shows classic preference panes (from a separate loader
// process) at the size the pane's view has when the pane loads, and scrolls
// that as a whole. So the view gets the available width and the full height
// of the page up front; the page itself (PaneView) never scrolls.
//
// 1.0.3 measured the height with NSHostingView.fittingSize before the view
// was on screen, which returned too little (the 400 pt minimum was used, so
// the page showed in a short window). 1.0.4 asks SwiftUI directly.

import Cocoa
import PreferencePanes
import SwiftUI
import os

private let log = Logger(subsystem: "com.local.HuaweiSMC.prefpane", category: "layout")

@objc(HuaweiSMCPane)
final class HuaweiSMCPane: NSPreferencePane {

    private let model = PaneModel()
    private var host: NSHostingView<PaneView>?

    override func loadMainView() -> NSView {
        model.refresh(details: true)             // real values before the first layout
        let host = NSHostingView(rootView: PaneView(model: model))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: pageSize())
        self.host = host
        mainView = host
        log.notice("HuaweiSMCPane loaded, size \(NSStringFromSize(host.frame.size), privacy: .public)")
        return host
    }

    /// The page's full size at the pane width, measured by SwiftUI itself
    /// (works before the view is on screen, unlike fittingSize).
    private func pageSize() -> NSSize {
        let measure = NSHostingController(rootView: PaneView(model: model))
        let fit = measure.sizeThatFits(in: NSSize(width: SettingsMetrics.paneWidth, height: 100_000))
        return NSSize(width: SettingsMetrics.paneWidth, height: max(300, ceil(fit.height)))
    }

    override func willSelect() { model.start() }

    override func didSelect() {
        // Keep the reported height right if the page changed (System Settings
        // may or may not follow later changes; every row is always present,
        // so the height normally stays the same).
        guard let host else { return }
        let size = pageSize()
        if host.frame.size != size { host.setFrameSize(size) }
        var chain: [String] = []
        var v = host.superview
        while let cur = v, chain.count < 8 {
            chain.append("\(type(of: cur)) \(NSStringFromSize(cur.frame.size))")
            v = cur.superview
        }
        log.notice("HuaweiSMCPane shown, size \(NSStringFromSize(host.frame.size), privacy: .public), in: \(chain.joined(separator: " < "), privacy: .public)")
    }

    override func didUnselect() { model.stop() }
}
