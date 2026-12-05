// HuaweiSMC settings pane for System Settings (principal class).
//
// System Settings still loads classic preference panes and shows them at the
// bottom of its sidebar. It puts the pane's main view inside its own scroll
// view, sized to whatever frame the pane reports. To look like Apple's own
// pages, the pane's view follows the visible area exactly (so that outer
// scroll view never scrolls) and the SwiftUI grouped Form scrolls by itself.

import Cocoa
import PreferencePanes
import SwiftUI

/// Root view that keeps itself the size of the area System Settings shows.
final class PaneRootView: NSView {
    private let host: NSView
    private weak var observed: NSView?

    init(host: NSView) {
        self.host = host
        super.init(frame: NSRect(x: 0, y: 0, width: 500, height: 600))
        autoresizingMask = [.width, .height]
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The view whose size is the visible area: the nearest clip view above
    /// us (System Settings' scroll view) if there is one, else our superview.
    private var container: NSView? {
        var v = superview
        while let cur = v {
            if cur is NSClipView { return cur }
            v = cur.superview
        }
        return superview
    }

    private var logged = 0

    /// Writes the views around the pane to the system log (1.0.2 diagnostics):
    ///   log show --last 5m --predicate 'eventMessage CONTAINS "HuaweiSMCPane"'
    private func logHierarchy(_ why: String) {
        guard logged < 6 else { return }
        logged += 1
        var lines = ["HuaweiSMCPane layout (\(why)): self \(NSStringFromRect(frame))"]
        var v = superview
        var depth = 0
        while let cur = v, depth < 12 {
            lines.append("HuaweiSMCPane   ^ \(type(of: cur)) frame \(NSStringFromRect(cur.frame)) bounds \(NSStringFromRect(cur.bounds))")
            v = cur.superview
            depth += 1
        }
        if let w = window { lines.append("HuaweiSMCPane   window content \(NSStringFromRect(w.contentLayoutRect))") }
        lines.forEach { NSLog("%@", $0) }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        watchContainer()
        fit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchContainer()
        fit()
        guard let w = window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(containerChanged),
                                               name: NSWindow.didResizeNotification, object: w)
        // System Settings finishes laying out its window after the pane is
        // added, so check again a few times.
        for delay in [0.05, 0.3, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.watchContainer()
                self?.fit()
                self?.logHierarchy("after \(delay) s")
            }
        }
    }

    override func layout() {
        super.layout()
        fit()
    }

    private func watchContainer() {
        guard let c = container, c !== observed else { return }
        if let old = observed { NotificationCenter.default.removeObserver(self, name: nil, object: old) }
        observed = c
        c.postsFrameChangedNotifications = true
        c.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(containerChanged),
                                               name: NSView.frameDidChangeNotification, object: c)
        NotificationCenter.default.addObserver(self, selector: #selector(containerChanged),
                                               name: NSView.boundsDidChangeNotification, object: c)
    }

    @objc private func containerChanged() { fit() }

    private func fit() {
        guard let c = container else { return }
        let size = c.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        if frame.size != size || frame.origin != .zero {
            setFrameOrigin(.zero)
            setFrameSize(size)
        }
        if host.frame != bounds { host.frame = bounds }
        // The outer scroll view now has nothing to scroll: hide its scroll bars.
        if let sv = c.enclosingScrollView {
            sv.hasHorizontalScroller = false
            sv.hasVerticalScroller = false
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }
}

@objc(HuaweiSMCPane)
final class HuaweiSMCPane: NSPreferencePane {

    private let model = PaneModel()
    private var rootView: NSView?          // keeps the main view alive

    override func loadMainView() -> NSView {
        let host = NSHostingView(rootView: PaneView(model: model))
        host.sizingOptions = []            // size comes from the root view, not from SwiftUI
        let root = PaneRootView(host: host)
        rootView = root
        mainView = root
        return root
    }

    override func willSelect() { model.start() }
    override func didUnselect() { model.stop() }
}
