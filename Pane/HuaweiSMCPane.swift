// HuaweiSMC settings pane for System Settings (principal class).
//
// System Settings still loads classic preference panes and shows them at the
// bottom of its sidebar. The pane's content is a SwiftUI grouped Form, the
// same layout Apple's own pages use.

import Cocoa
import PreferencePanes
import SwiftUI

@objc(HuaweiSMCPane)
final class HuaweiSMCPane: NSPreferencePane {

    private let model = PaneModel()
    private var hostView: NSView?          // keeps the main view alive

    override func loadMainView() -> NSView {
        let host = NSHostingView(rootView: PaneView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 715, height: 680)
        host.autoresizingMask = [.width, .height]
        if #available(macOS 13.0, *) { host.sizingOptions = [] }   // let System Settings size it
        hostView = host
        mainView = host
        return host
    }

    override func willSelect() { model.start() }
    override func didUnselect() { model.stop() }
}
