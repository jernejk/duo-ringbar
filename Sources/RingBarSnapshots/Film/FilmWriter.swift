import AppKit
import RingBarCore

/// A film is a function from time to picture. Any frame can be drawn alone, looked at and drawn again.
@MainActor
protocol Film: AnyObject, Sendable {
    nonisolated var length: Double { get }
    /// What only the main thread can draw at this moment, a celebration for instance. Asked for in order.
    func scene(_ t: Double) -> CGImage?
    nonisolated func draw(_ t: Double, on c: Canvas, scene: CGImage?)
}

/// `--film tour <file.mp4> [sound]` writes a film, `--film tour <file.png> [step [from [to]]]` a sheet of small pictures,
/// and `--film tour <folder> <seconds>…` single frames.
@MainActor
func makeFilm(_ arguments: [String]) async throws {
    guard arguments.count > 1, ["tour", "gallery", "changes", "demo"].contains(arguments[0]) else {
        print("usage: RingBarSnapshots --film tour|gallery|changes|demo <file.mp4> [sound] | <file.png> [step [from [to]]] | <folder> <seconds>…")
        exit(2)
    }
    let place = URL(fileURLWithPath: arguments[1]), rest = Array(arguments.dropFirst(2)), numbers = rest.compactMap(Double.init)
    let film: any Film
    switch arguments[0] {
    case "gallery": film = Reel()
    case "demo", "changes":
        film = try Highlights(folder: place.deletingLastPathComponent().deletingLastPathComponent(), changes: arguments[0] == "changes")
    default: film = try await Tour()
    }
    switch place.pathExtension {
    case "mp4":
        let original = arguments[0] == "tour"
        try FilmWriter.movie(film, to: place, sound: rest.first.map { URL(fileURLWithPath: $0) },
                             width: original ? 2560 : 1920, rate: original ? 60 : 30)
    case "png": try FilmWriter.sheet(film, step: numbers.first ?? 2, from: numbers.dropFirst().first ?? 0, to: numbers.dropFirst(2).first ?? film.length, file: place)
    default: try FilmWriter.stills(film, at: numbers, to: place)
    }
}

@MainActor
enum FilmWriter {
    private struct Slot: @unchecked Sendable {
        let memory: UnsafeMutableRawPointer, bytes: Int, canvas: Canvas
        init(width: Int, height: Int) {
            bytes = width * height * 4
            memory = .allocate(byteCount: bytes, alignment: 64)
            let c = CGContext(data: memory, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: Canvas.space, bitmapInfo: Canvas.format)!
            c.translateBy(x: 0, y: CGFloat(height))
            c.scaleBy(x: CGFloat(width) / Canvas.size.width, y: -CGFloat(height) / Canvas.size.height)
            canvas = Canvas(c: c)
        }
    }

    nonisolated private static func paint(_ film: any Film, _ slots: [Slot], _ jobs: [(t: Double, scene: CGImage?)]) {
        DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
            autoreleasepool {
                let canvas = slots[i].canvas
                canvas.c.saveGState()
                canvas.box(CGRect(origin: .zero, size: Canvas.size), RGBA(0, 0, 0))
                film.draw(jobs[i].t, on: canvas, scene: jobs[i].scene)
                canvas.c.restoreGState()
            }
        }
    }

    static func stills(_ film: any Film, at moments: [Double], to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let slot = Slot(width: 1_920, height: 1_080)
        for t in moments.sorted() {
            paint(film, [slot], [(t, film.scene(t))])
            guard let image = slot.canvas.c.makeImage() else { throw CocoaError(.fileWriteUnknown) }
            try RingRenderer.writePNG(image, to: folder.appendingPathComponent(String(format: "%06.2f.png", t)))
        }
    }

    /// Small pictures in rows, `step` seconds apart.
    static func sheet(_ film: any Film, step: Double, from: Double = 0, to end: Double, file: URL) throws {
        let columns = 4, width = 640, height = 360, count = Int(((end - from) / step).rounded(.up)), rows = (count + columns - 1) / columns
        guard let page = CGContext(data: nil, width: width * columns, height: height * rows, bitsPerComponent: 8, bytesPerRow: 0, space: Canvas.space, bitmapInfo: Canvas.format) else { throw CocoaError(.fileWriteUnknown) }
        page.interpolationQuality = .high
        let slot = Slot(width: 1_280, height: 720)
        for i in 0..<count {
            let t = from + Double(i) * step
            paint(film, [slot], [(t, film.scene(t))])
            guard let image = slot.canvas.c.makeImage() else { throw CocoaError(.fileWriteUnknown) }
            let box = CGRect(x: width * (i % columns), y: height * (rows - 1 - i / columns), width: width, height: height)
            page.draw(image, in: box)
            page.setStrokeColor(CGColor(gray: 0.35, alpha: 1))
            page.stroke(box)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: page, flipped: false)
            NSAttributedString(string: String(format: " %.1f ", t), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 17, weight: .bold), .foregroundColor: NSColor.black, .backgroundColor: NSColor.systemYellow])
                .draw(at: CGPoint(x: box.minX + 5, y: box.maxY - 26))
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let image = page.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        try RingRenderer.writePNG(image, to: file)
    }

    static func movie(_ film: any Film, to file: URL, sound: URL?, width: Int = 2_560, rate: Int = 60) throws {
        let height = width * 9 / 16, frames = Int((film.length * Double(rate)).rounded()), group = 12
        let folders = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        guard let tool = folders.map({ $0 + "/ffmpeg" }).first(where: FileManager.default.isExecutableFile) else { print("ffmpeg is missing"); exit(1) }
        let encoder = Process(), pipe = Pipe()
        encoder.executableURL = URL(fileURLWithPath: tool)
        encoder.arguments = ["-hide_banner", "-loglevel", "error", "-y", "-f", "rawvideo", "-pixel_format", "bgra", "-video_size", "\(width)x\(height)", "-framerate", "\(rate)", "-i", "-"]
            + (sound.map { ["-i", $0.path, "-map", "0:v", "-map", "1:a", "-af", "afade=t=out:st=\(film.length-2):d=2", "-t", String(film.length), "-c:a", "aac", "-b:a", "160k"] } ?? [])
            + ["-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p", "-c:v", "libx264", "-preset", "veryfast", "-crf", "19", "-tune", "animation",
               "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-movflags", "+faststart", file.path]
        encoder.standardInput = pipe
        try encoder.run()
        let slots = (0..<group).map { _ in Slot(width: width, height: height) }, began = Date()
        for first in stride(from: 0, to: frames, by: group) {
            let times = (first..<min(first + group, frames)).map { Double($0) / Double(rate) }
            paint(film, slots, times.map { ($0, film.scene($0)) })
            for i in times.indices { try pipe.fileHandleForWriting.write(contentsOf: Data(bytesNoCopy: slots[i].memory, count: slots[i].bytes, deallocator: .none)) }
            if first % (group * 50) == 0 { print("\(first) of \(frames) frames, \(Int(Date().timeIntervalSince(began))) s") }
        }
        try pipe.fileHandleForWriting.close()
        encoder.waitUntilExit()
        print("\(file.lastPathComponent): \(frames) frames in \(Int(Date().timeIntervalSince(began))) s, encoder \(encoder.terminationStatus)")
        if encoder.terminationStatus != 0 { exit(1) }
    }
}
