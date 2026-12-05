// HuaweiSMC settings pane for System Settings (principal class).
//
// System Settings shows classic preference panes (from a separate loader
// process) at the size the pane's view has when the pane loads, and scrolls
// that as a whole. So the view gets the classic pane width and the full
// height of the page up front; the page itself (PaneView) never scrolls.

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
        host.frame = NSRect(origin: .zero, size: pageSize(host))
        self.host = host
        mainView = host
        log.notice("HuaweiSMCPane loaded, size \(NSStringFromSize(host.frame.size), privacy: .public)")
        return host
    }

    /// The page's full size at the classic pane width.
    private func pageSize(_ host: NSHostingView<PaneView>) -> NSSize {
        host.layoutSubtreeIfNeeded()
        let fit = host.fittingSize
        return NSSize(width: SettingsMetrics.paneWidth, height: max(400, ceil(fit.height)))
    }

    override func willSelect() { model.start() }

    override func didSelect() {
        // Keep the reported height right if the page changed (System Settings
        // may or may not follow later changes; every row is always present,
        // so the height normally stays the same).
        guard let host else { return }
        let size = pageSize(host)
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
