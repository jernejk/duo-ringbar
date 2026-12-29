import AppKit
import AVFoundation
import MacReactions
import Metal
import RingBarCelebrations
import RingBarCore
import SpriteKit

/// Draws celebrations off screen, frame by frame, from a fixed seed. The same frames make the contact sheets that show a
/// scene at a glance and the clips for the tour.
@MainActor
final class SceneCamera {
    let size: CGSize, scale: CGFloat
    private let scene: ReactionScene
    private let renderer: SKRenderer
    private let queue: MTLCommandQueue
    private let target: MTLTexture
    private(set) var isPlaying = true
    private(set) var time: TimeInterval = 0

    init?(_ event: CelebrationEvent, size: CGSize, scale: CGFloat, now: Date, still: Bool = false, seed: UInt64 = 7, effect: Reaction? = nil) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.size = size
        self.scale = scale
        self.queue = queue
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width * scale), height: Int(size.height * scale), mipmapped: false)
        shape.usage = [.renderTarget, .shaderRead]
        shape.storageMode = .shared
        guard let target = device.makeTexture(descriptor: shape) else { return nil }
        self.target = target
        renderer = SKRenderer(device: device)
        scene = ReactionScene(size: size)
        scene.scaleMode = .fill
        renderer.scene = scene
        scene.isPaused = true
        LabEffect.register()
        if effect == nil { LabEffect.next = .init(event: event, caption: CelebrationCaption(event, now: now)) }
        scene.begin(token: ReactionToken(), reaction: effect ?? LabEffect.reaction,
                    configuration: .init(reduceMotion: still ? .alwaysReduce : .ignore, seed: seed)) { [weak self] in self?.isPlaying = false }
        scene.advance(by: 0.0001)
    }

    func advance(by delta: TimeInterval) {
        time += delta
        scene.advance(by: delta)
    }

    func picture() -> CGImage? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let buffer = queue.makeCommandBuffer() else { return nil }
        renderer.update(atTime: time)
        renderer.render(withViewport: CGRect(x: 0, y: 0, width: target.width, height: target.height), commandBuffer: buffer, renderPassDescriptor: pass)
        buffer.commit()
        buffer.waitUntilCompleted()
        let row = target.width * 4
        var bytes = [UInt8](repeating: 0, count: row * target.height)
        target.getBytes(&bytes, bytesPerRow: row, from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
        guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: target.width, height: target.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// A plain desktop to put behind a scene: a soft wallpaper and a menu bar.
func drawDesktop(_ context: CGContext, _ size: CGSize, dark: Bool = true) {
    let colours = dark ? [RGBA(0.13, 0.17, 0.30), RGBA(0.30, 0.22, 0.42), RGBA(0.60, 0.36, 0.42)] : [RGBA(0.62, 0.78, 0.93), RGBA(0.83, 0.87, 0.94), RGBA(0.97, 0.88, 0.80)]
    if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colours.map(\.cgColor) as CFArray, locations: [0, 0.6, 1]) {
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    let bar = 30 * size.width / 1_440
    context.setFillColor((dark ? RGBA(0, 0, 0, 0.35) : RGBA(1, 1, 1, 0.45)).cgColor)
    context.fill(CGRect(x: 0, y: size.height - bar, width: size.width, height: bar))
}

/// The README's picture: twelve scenes, each at the moment that tells it.
@MainActor
func renderCelebrationPoster(to file: URL) throws {
    let now = Date(timeIntervalSince1970: 1_798_000_000), size = CGSize(width: 1_440, height: 900), cell = CGSize(width: 800, height: 500), gap: CGFloat = 12
    let picks: [(kind: CelebrationKind, lab: ProviderKind, moment: TimeInterval, far: Bool)] = [
        (.surpriseReset, .codex, 2.7, false), (.surpriseReset, .claude, 2.55, false), (.bankedReset, .codex, 1.45, false),
        (.monthlyReset, .copilot, 1.75, false), (.weeklyReset, .claude, 3.4, false), (.weeklyReset, .antigravity, 2.3, false),
        (.out, .copilot, 3.4, false), (.out, .claude, 3.3, false), (.out, .codex, 3.75, false),
        (.overPace, .codex, 3.1, false), (.overPace, .claude, 2.6, true), (.overPace, .copilot, 3.6, true),
    ]
    let width = cell.width * 3 + gap * 4, height = cell.height * 4 + gap * 5, samples = CelebrationEvent.samples(now: now)
    guard let page = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
    page.interpolationQuality = .high
    for (i, pick) in picks.enumerated() {
        guard let event = samples.first(where: { $0.kind == pick.kind && $0.provider == pick.lab && $0.far == pick.far }),
              let camera = SceneCamera(event, size: size, scale: 1, now: now) else { throw CocoaError(.fileWriteUnknown) }
        while camera.isPlaying, camera.time < pick.moment { camera.advance(by: 1 / 60) }
        let box = CGRect(x: gap + (cell.width + gap) * CGFloat(i % 3), y: gap + (cell.height + gap) * CGFloat(3 - i / 3), width: cell.width, height: cell.height)
        page.saveGState()
        page.addPath(CGPath(roundedRect: box, cornerWidth: 18, cornerHeight: 18, transform: nil))
        page.clip()
        page.translateBy(x: box.minX, y: box.minY)
        page.scaleBy(x: cell.width / size.width, y: cell.height / size.height)
        drawDesktop(page, size, dark: true)
        if let picture = camera.picture() { page.draw(picture, in: CGRect(origin: .zero, size: size)) }
        page.restoreGState()
    }
    guard let image = page.makeImage(),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: file)
    print("celebrations: \(Int(width))×\(Int(height))")
}

/// One contact sheet per sample: the scene at ten moments. With "at:1.9" it is one large picture of that moment instead.
@MainActor
func renderCelebrationSheets(only filter: Set<String>, to folder: URL) throws {
    let names = filter.filter { !$0.hasPrefix("at:") }, moments = filter.compactMap { $0.hasPrefix("at:") ? Double($0.dropFirst(3)) : nil }.sorted()
    let now = Date(timeIntervalSince1970: 1_798_000_000), size = CGSize(width: 1_440, height: 900), columns = 5, rows = 2
    let cell = CGSize(width: 640, height: 400)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (index, event) in CelebrationEvent.samples(now: now).enumerated() {
        let name = (event.far ? "far-" : "") + "\(event.kind.rawValue)-\(event.provider.rawValue)"
        guard names.isEmpty || names.contains(name) || names.contains(event.kind.rawValue) || names.contains(event.provider.rawValue) else { continue }
        guard let camera = SceneCamera(event, size: size, scale: 1, now: now, still: names.contains("still")) else { throw CocoaError(.fileWriteUnknown) }
        if !moments.isEmpty {
            for moment in moments {
                while camera.isPlaying, camera.time < moment { camera.advance(by: 1 / 60) }
                guard let page = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
                drawDesktop(page, size, dark: index % 2 == 0)
                if let picture = camera.picture() { page.draw(picture, in: CGRect(origin: .zero, size: size)) }
                guard let image = page.makeImage(),
                      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                try png.write(to: folder.appendingPathComponent(String(format: "%02d-%@-%.2f.png", index + 1, name, moment)))
            }
            continue
        }
        // Play it through once to learn its length.
        while camera.isPlaying, camera.time < 12 { camera.advance(by: 1 / 60) }
        let length = camera.time
        guard let film = SceneCamera(event, size: size, scale: 1, now: now, still: names.contains("still")),
              let sheet = CGContext(data: nil, width: Int(cell.width) * columns, height: Int(cell.height) * rows, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
        sheet.interpolationQuality = .high
        for i in 0..<(columns * rows) {
            let moment = length * (Double(i) + 0.55) / Double(columns * rows)
            while film.isPlaying, film.time < moment { film.advance(by: 1 / 60) }
            let origin = CGPoint(x: cell.width * CGFloat(i % columns), y: cell.height * CGFloat(rows - 1 - i / columns))
            sheet.saveGState()
            sheet.clip(to: CGRect(origin: origin, size: cell))
            sheet.translateBy(x: origin.x, y: origin.y)
            sheet.scaleBy(x: cell.width / size.width, y: cell.height / size.height)
            drawDesktop(sheet, size, dark: index % 2 == 0)
            if let picture = film.picture() { sheet.draw(picture, in: CGRect(origin: .zero, size: size)) }
            sheet.restoreGState()
            sheet.setStrokeColor(RGBA(0, 0, 0).cgColor)
            sheet.stroke(CGRect(origin: origin, size: cell))
        }
        guard let image = sheet.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: folder.appendingPathComponent(String(format: "%02d-%@.png", index + 1, name)))
        print(String(format: "%@ %.1f s", name, length))
    }
}
