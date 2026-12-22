import SwiftUI

@MainActor public final class DashboardWindowController: NSWindowController, NSWindowDelegate {
    public let model: DashboardModel
    private var ticker: Task<Void, Never>?
    deinit { ticker?.cancel() }

    public init(model: DashboardModel) {
        self.model = model
        let window = NSWindow(contentViewController: NSHostingController(rootView: DashboardView(model: model)))
        window.title = "RingBar — Usage dashboard"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(.init(width: 1160, height: 770))
        window.contentMinSize = .init(width: 940, height: 460)
        window.center()
        window.setFrameAutosaveName("RingBarDashboard")
        super.init(window: window)
        window.delegate = self
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public func present() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        startClock()
    }

    /// The clock runs only while the window is open.
    func startClock() {
        guard ticker == nil, !(model.history is FixtureHistory) else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.model.advance(to: Date())
            }
        }
    }

    var isTicking: Bool { ticker != nil }

    /// Login Items may have changed in System Settings while that was in front.
    public func windowDidBecomeKey(_ notification: Notification) { model.readLogin() }

    public func windowWillClose(_ notification: Notification) {
        ticker?.cancel()
        ticker = nil
    }
}
