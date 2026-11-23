import SwiftUI

@MainActor public final class DashboardWindowController: NSWindowController {
    public let model: DashboardModel

    public init(model: DashboardModel) {
        self.model = model
        let window = NSWindow(contentViewController: NSHostingController(rootView: DashboardView(model: model)))
        window.title = "RingBar — Usage dashboard"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(.init(width: 1040, height: 700))
        window.contentMinSize = .init(width: 940, height: 460)
        window.center()
        window.setFrameAutosaveName("RingBarDashboard")
        super.init(window: window)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public func present() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
