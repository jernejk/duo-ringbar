import AppKit
import ImageIO
import UniformTypeIdentifiers
import SwiftUI
import RingBarCore
import RingBarDashboard

/// Exercise the live scrolling hierarchy with sample data. The full-page snapshots
/// deliberately render the settled view, so they cannot test navigation transitions.
@MainActor func renderMotionFrames(preview: Bool = false) async throws {
    _ = NSApplication.shared
    let fixture = FixtureHistory()
    let size = CGSize(width: 1160, height: 770)
    var frames: [(image: CGImage, delay: Double)] = []
    for still in preview ? [false] : [false, true] {
        var config = FixtureHistory.config
        config.celebrations.reduceMotion = still ? "always" : "system"
        let model = DashboardModel(history: fixture, states: fixture.states, config: config,
                                   now: fixture.end, price: FixtureHistory.price)
        await model.load()
        let view = DashboardView(model: model).frame(width: size.width, height: size.height).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        // Keep the actual pointer away from the sample legend during capture.
        window.setFrameOrigin(NSPoint(x: NSEvent.mouseLocation.x + 20, y: NSEvent.mouseLocation.y + 20))
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let prefix = still ? "reduced" : "standard"
        let pages: [DashboardPage] = [.limits, .pace, .cost]
        for page in pages {
            model.page = page
            let clock = ContinuousClock()
            let begin = clock.now
            let times = preview ? Array(stride(from: 0, through: 900, by: 50)) : [0, 90, 220, 360, 620, 820]
            for ms in times {
                try await clock.sleep(until: begin.advanced(by: .milliseconds(ms)))
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                host.cacheDisplay(in: host.bounds, to: rep)
                guard let image = rep.cgImage else { throw CocoaError(.fileWriteUnknown) }
                if preview {
                    frames.append((image, ms == times.last ? 1.35 : 0.05))
                } else {
                    try write(image, "\(prefix)-\(page.rawValue)-\(ms).png")
                }
            }
        }
    }
    guard preview else { return }
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let url = outDir.appendingPathComponent("RingBar.gif")
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil)
        else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    for frame in frames {
        CGImageDestinationAddImage(dest, frame.image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: frame.delay]] as CFDictionary)
    }
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
}
