import CoreGraphics
import Foundation

public struct RGBA: Sendable, Hashable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("#") else { return nil }
        s.removeFirst()
        guard s.count == 6 || s.count == 8, s.allSatisfy(\.isHexDigit), let v = UInt64(s, radix: 16) else { return nil }
        if s.count == 6 {
            self.init(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255, 1)
        } else {
            self.init(Double((v >> 24) & 0xFF) / 255, Double((v >> 16) & 0xFF) / 255,
                      Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
        }
    }

    public func withAlpha(_ alpha: Double) -> RGBA { RGBA(r, g, b, alpha) }

    public static func lerp(_ x: RGBA, _ y: RGBA, _ t: Double) -> RGBA {
        let t = min(max(t, 0), 1)
        return RGBA(x.r + (y.r - x.r) * t, x.g + (y.g - x.g) * t, x.b + (y.b - x.b) * t, x.a + (y.a - x.a) * t)
    }

    /// Keep the brand hue while moving the fill into a readable luminance band.
    public func allowanceColor(_ appearance: Appearance) -> RGBA {
        let lightness = 0.299 * r + 0.587 * g + 0.114 * b
        let target = appearance == .dark ? 0.84 : 0.29
        if appearance == .dark {
            return Self.lerp(self, RGBA(1, 1, 1), max(0, target - lightness) / max(1 - lightness, 0.001))
        }
        return Self.lerp(self, RGBA(0, 0, 0), max(0, lightness - target) / max(lightness, 0.001))
    }

    public var cgColor: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, a])!
    }

    public var quantized: RGBA8 {
        RGBA8(r: UInt8((r * 255).rounded()), g: UInt8((g * 255).rounded()),
              b: UInt8((b * 255).rounded()), a: UInt8((a * 255).rounded()))
    }
}

public struct RGBA8: Sendable, Hashable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8
    public var a: UInt8

    public var rgba: RGBA { RGBA(Double(r) / 255, Double(g) / 255, Double(b) / 255, Double(a) / 255) }
}

public enum Appearance: String, Sendable, Hashable, CaseIterable {
    case light
    case dark
}

public struct Palette: Sendable {
    public var track: RGBA
    public var unknown: RGBA
    public var yellow: RGBA
    public var orange: RGBA
    public var red: RGBA
    public var orangeAlpha = 0.35
    public var redAlpha = 0.85

    public static func forAppearance(_ appearance: Appearance, monochrome: Bool) -> Palette {
        if monochrome {
            let black = RGBA(0, 0, 0)
            return Palette(track: black.withAlpha(0.28), unknown: black.withAlpha(0.45),
                           yellow: black, orange: black, red: black)
        }
        switch appearance {
        case .dark:
            return Palette(track: RGBA(1, 1, 1, 0.22), unknown: RGBA(1, 1, 1, 0.45),
                           yellow: RGBA(hex: "#FFD60A")!, orange: RGBA(hex: "#FF9F0A")!, red: RGBA(hex: "#FF453A")!,
                           orangeAlpha: 0.55, redAlpha: 0.9)
        case .light:
            return Palette(track: RGBA(0, 0, 0, 0.16), unknown: RGBA(0, 0, 0, 0.38),
                           yellow: RGBA(hex: "#D9A400")!, orange: RGBA(hex: "#EB7A00")!, red: RGBA(hex: "#D92D20")!)
        }
    }
}

public enum Shade {
    public static func indicator(burn: Bool, position: Double, opacity: Double, appearance: Appearance,
                                 monochrome: Bool = false) -> RGBA {
        let palette = Palette.forAppearance(appearance, monochrome: monochrome)
        let base = burn && !monochrome
            ? (appearance == .dark ? RGBA(0.69, 1, 0.22) : RGBA(0.22, 0.51, 0.02))
            : color(position: position, opacity: opacity, palette: palette)
        return base.withAlpha(burn ? 0.8 + 0.2 * position * opacity : max(0.78, base.a))
    }

    public static func alpha(position s: Double, orange: Double = 0.35, red: Double = 0.85) -> Double {
        if s <= 0 { return 0 }
        if s < 0.5 { return orange * smoothstep(s / 0.5) }
        return orange + (red - orange) * min((s - 0.5) / 0.5, 1)
    }

    public static func color(position s: Double, opacity: Double = 1, palette: Palette) -> RGBA {
        let base = s < 0.5 ? RGBA.lerp(palette.yellow, palette.orange, s / 0.5)
                           : RGBA.lerp(palette.orange, palette.red, (s - 0.5) / 0.5)
        let a = alpha(position: s, orange: palette.orangeAlpha, red: palette.redAlpha)
        return base.withAlpha(a * min(max(opacity, 0), 1))
    }

    static func smoothstep(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }
}
