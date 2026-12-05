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

    /// The view whose size is the visible area: the clip view of System
    /// Settings' scroll view if there is one, else our superview.
    private var container: NSView? {
        enclosingScrollView?.contentView ?? superview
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
        if let sv = enclosingScrollView {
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
