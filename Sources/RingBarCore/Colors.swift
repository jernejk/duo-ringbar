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

    /// The brand colour for the icon, the dropdown and the dashboard: brand hue and chroma kept, OKLCH lightness moved
    /// into a band that reads on that appearance's bars. See `BrandInk`.
    public func allowanceColor(_ appearance: Appearance) -> RGBA { BrandInk.color(self, appearance) }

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

public struct AccessibilityStyle: Sendable, Hashable {
    public var increaseContrast: Bool
    public var differentiateWithoutColor: Bool

    public init(increaseContrast: Bool = false, differentiateWithoutColor: Bool = false) {
        self.increaseContrast = increaseContrast
        self.differentiateWithoutColor = differentiateWithoutColor
    }

    public static let standard = AccessibilityStyle()
}

public struct Palette: Sendable {
    /// The hairline that stands for the used part of a segment.
    public var track: RGBA
    public var unknown: RGBA
    /// The over-pace family is red only, so it never reads as Claude's terracotta. The three stops keep their old
    /// names for the pace tests and the dropdown; today they are one red and only the alpha ramps.
    public var yellow: RGBA
    public var orange: RGBA
    public var red: RGBA
    /// The burn side ("Room to burn"): lime, a different hue from Codex's teal.
    public var burn: RGBA = RGBA(0, 0, 0)
    /// The keyline under each band, so a fill separates from mid-tone bars (JK's slate).
    public var keyline: RGBA = RGBA(0, 0, 0, 0)
    public var orangeAlpha = 0.35
    public var redAlpha = 0.85

    public static func forAppearance(_ appearance: Appearance, monochrome: Bool, increaseContrast: Bool = false) -> Palette {
        if monochrome {
            let black = RGBA(0, 0, 0)
            return Palette(track: black.withAlpha(increaseContrast ? 0.55 : 0.32), unknown: black.withAlpha(increaseContrast ? 0.75 : 0.45),
                           yellow: black, orange: black, red: black, burn: black, orangeAlpha: increaseContrast ? 0.95 : 0.8, redAlpha: 1)
        }
        switch appearance {
        case .dark:
            let red = IndicatorInk.over(.dark)
            return Palette(track: RGBA(1, 1, 1, increaseContrast ? 0.56 : 0.30), unknown: RGBA(1, 1, 1, increaseContrast ? 0.80 : 0.50), yellow: red, orange: red, red: red,
                           burn: IndicatorInk.burn(.dark), keyline: RGBA(0.03, 0.04, 0.07, 0.42),
                           orangeAlpha: increaseContrast ? 0.95 : 0.8, redAlpha: 1)
        case .light:
            let red = IndicatorInk.over(.light)
            return Palette(track: RGBA(0, 0, 0, increaseContrast ? 0.50 : 0.22), unknown: RGBA(0, 0, 0, increaseContrast ? 0.75 : 0.42), yellow: red, orange: red, red: red,
                           burn: IndicatorInk.burn(.light), keyline: RGBA(1, 1, 1, 0.55),
                           orangeAlpha: increaseContrast ? 0.95 : 0.8, redAlpha: 1)
        }
    }
}

/// The icon's pace wedges, chosen in CIEDE2000 against every brand ink (≥ 20) and against each other.
public enum IndicatorInk {
    /// Over pace, far over and used up: crimson, hue ≈ 15° in OKLCH, clear of Claude's 39°.
    public static func over(_ appearance: Appearance) -> RGBA {
        appearance == .dark ? RGBA(hex: "#F0144E")! : RGBA(hex: "#B8003F")!
    }

    /// Room to burn: lime, hue ≈ 130° in OKLCH, clear of Codex's 170°.
    public static func burn(_ appearance: Appearance) -> RGBA {
        appearance == .dark ? RGBA(hex: "#AEEA50")! : RGBA(hex: "#5E9E00")!
    }

    /// Status text in each family, lighter (dark) or darker (light) than the wedge so 11 pt text clears 4.5:1.
    public static func overText(_ appearance: Appearance) -> RGBA {
        appearance == .dark ? RGBA(hex: "#FF6B83")! : RGBA(hex: "#B0003A")!
    }

    public static func burnText(_ appearance: Appearance) -> RGBA {
        appearance == .dark ? RGBA(hex: "#B8EC6A")! : RGBA(hex: "#3D7300")!
    }

    /// The weakest over wedge still reads at 18 pt; the ramp runs from here to solid at far over and used up.
    public static let minimumOverAlpha = 0.70
    /// Burn ramps from here to `maximumBurnAlpha` as the catch-up multiple grows. It tops out below solid so a
    /// nudge to use more never outshouts a red warning.
    public static let minimumBurnAlpha = 0.72
    public static let maximumBurnAlpha = 0.92
}

public enum Shade {
    /// The wedge colour, shared by the icon and the dropdown's glyphs: red family over, lime burn, each with a floor
    /// so every over, far-over or burn status shows.
    public static func indicator(burn: Bool, position: Double, opacity: Double, appearance: Appearance,
                                 monochrome: Bool = false, increaseContrast: Bool = false) -> RGBA {
        let palette = Palette.forAppearance(appearance, monochrome: monochrome, increaseContrast: increaseContrast)
        let strength = min(max(position, 0), 1) * min(max(opacity, 0), 1)
        if burn {
            let floor = increaseContrast ? 0.86 : IndicatorInk.minimumBurnAlpha
            return palette.burn.withAlpha(floor + (IndicatorInk.maximumBurnAlpha - floor) * strength)
        }
        let ramp = color(position: position, opacity: opacity, palette: palette)
        // A template image has no hue to spare, so over is a solid wedge there.
        return ramp.withAlpha(max((monochrome || increaseContrast) ? 0.9 : IndicatorInk.minimumOverAlpha, ramp.a))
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

// MARK: - OKLab / OKLCH and CIEDE2000

/// A colour in OKLCH: perceptual lightness `l` (0–1), chroma `c` and hue `h` in degrees (0–360).
public struct OKLCH: Sendable, Hashable {
    public var l: Double
    public var c: Double
    public var h: Double

    public init(l: Double, c: Double, h: Double) {
        self.l = l
        self.c = c
        self.h = h
    }

    /// Hue distance in degrees, 0–180.
    public static func hueDistance(_ x: Double, _ y: Double) -> Double {
        let d = abs((x - y).truncatingRemainder(dividingBy: 360))
        return d > 180 ? 360 - d : d
    }
}

extension RGBA {
    static func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func gamma(_ v: Double) -> Double { v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }

    /// OKLab (Björn Ottosson, 2020) from sRGB.
    public var oklab: (l: Double, a: Double, b: Double) {
        let r = Self.linear(r), g = Self.linear(g), b = Self.linear(b)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    /// Linear-light sRGB from OKLab, unclamped (out-of-gamut colours fall outside 0–1).
    static func linearRGB(oklab L: Double, _ a: Double, _ b: Double) -> (Double, Double, Double) {
        let l = pow(L + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(L - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(L - 0.0894841775 * a - 1.2914855480 * b, 3)
        return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }

    public var oklch: OKLCH {
        let (l, a, b) = oklab
        let h = atan2(b, a) * 180 / .pi
        return OKLCH(l: l, c: (a * a + b * b).squareRoot(), h: h < 0 ? h + 360 : h)
    }

    /// From OKLCH, clamped into sRGB. Use `gamutMapped(_:)` when the hue must survive exactly.
    public init(oklch c: OKLCH, alpha: Double = 1) {
        let (r, g, b) = Self.linearRGB(oklab: c.l, c.c * cos(c.h * .pi / 180), c.c * sin(c.h * .pi / 180))
        func channel(_ v: Double) -> Double { Self.gamma(min(max(v, 0), 1)) }
        self.init(channel(r), channel(g), channel(b), alpha)
    }

    public static func inGamut(_ c: OKLCH) -> Bool {
        let (r, g, b) = linearRGB(oklab: c.l, c.c * cos(c.h * .pi / 180), c.c * sin(c.h * .pi / 180))
        let e = 1e-6
        return [r, g, b].allSatisfy { $0 >= -e && $0 <= 1 + e }
    }

    /// The colour at this lightness and hue with as much of the wanted chroma as sRGB allows.
    public static func gamutMapped(_ c: OKLCH, alpha: Double = 1) -> RGBA {
        guard !inGamut(c) else { return RGBA(oklch: c, alpha: alpha) }
        var lo = 0.0, hi = c.c
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if inGamut(OKLCH(l: c.l, c: mid, h: c.h)) { lo = mid } else { hi = mid }
        }
        return RGBA(oklch: OKLCH(l: c.l, c: lo, h: c.h), alpha: alpha)
    }

    /// CIELAB (D65), for ΔE.
    public var lab: (l: Double, a: Double, b: Double) {
        let r = Self.linear(r), g = Self.linear(g), b = Self.linear(b)
        let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
        let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
        let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        return (116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }

    /// WCAG relative luminance.
    public var luminance: Double { 0.2126 * Self.linear(r) + 0.7152 * Self.linear(g) + 0.0722 * Self.linear(b) }

    /// WCAG contrast ratio, 1–21.
    public static func contrast(_ x: RGBA, _ y: RGBA) -> Double {
        let a = x.luminance, b = y.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// This colour composited over an opaque background (in sRGB, as CoreGraphics blends).
    public func over(_ background: RGBA) -> RGBA {
        RGBA(r * a + background.r * (1 - a), g * a + background.g * (1 - a), b * a + background.b * (1 - a), 1)
    }

    /// CIEDE2000 colour difference (Sharma, Wu and Dalal, 2005). About 2 is just noticeable; 20 is clearly different.
    public static func deltaE2000(_ x: RGBA, _ y: RGBA) -> Double { deltaE2000(lab: x.lab, y.lab) }

    /// CIEDE2000 between two CIELAB colours.
    public static func deltaE2000(lab x: (l: Double, a: Double, b: Double), _ y: (l: Double, a: Double, b: Double)) -> Double {
        let (l1, a1, b1) = x, (l2, a2, b2) = y
        let deg = Double.pi / 180
        let c1 = (a1 * a1 + b1 * b1).squareRoot(), c2 = (a2 * a2 + b2 * b2).squareRoot()
        let cMean = (c1 + c2) / 2
        let g = 0.5 * (1 - (pow(cMean, 7) / (pow(cMean, 7) + pow(25, 7))).squareRoot())
        let a1p = (1 + g) * a1, a2p = (1 + g) * a2
        let c1p = (a1p * a1p + b1 * b1).squareRoot(), c2p = (a2p * a2p + b2 * b2).squareRoot()
        func hue(_ b: Double, _ a: Double) -> Double {
            if a == 0 && b == 0 { return 0 }
            let h = atan2(b, a) / deg
            return h < 0 ? h + 360 : h
        }
        let h1p = hue(b1, a1p), h2p = hue(b2, a2p)
        let dL = l2 - l1, dC = c2p - c1p
        var dh = 0.0
        if c1p * c2p != 0 {
            dh = h2p - h1p
            if dh > 180 { dh -= 360 } else if dh < -180 { dh += 360 }
        }
        let dH = 2 * (c1p * c2p).squareRoot() * sin(dh / 2 * deg)
        let lMean = (l1 + l2) / 2, cpMean = (c1p + c2p) / 2
        var hMean = h1p + h2p
        if c1p * c2p != 0 {
            if abs(h1p - h2p) <= 180 { hMean /= 2 } else { hMean = hMean < 360 ? (hMean + 360) / 2 : (hMean - 360) / 2 }
        }
        let t = 1 - 0.17 * cos((hMean - 30) * deg) + 0.24 * cos(2 * hMean * deg)
            + 0.32 * cos((3 * hMean + 6) * deg) - 0.20 * cos((4 * hMean - 63) * deg)
        let dTheta = 30 * exp(-pow((hMean - 275) / 25, 2))
        let rc = 2 * (pow(cpMean, 7) / (pow(cpMean, 7) + pow(25, 7))).squareRoot()
        let sl = 1 + 0.015 * pow(lMean - 50, 2) / (20 + pow(lMean - 50, 2)).squareRoot()
        let sc = 1 + 0.045 * cpMean, sh = 1 + 0.015 * cpMean * t
        let rt = -sin(2 * dTheta * deg) * rc
        return (pow(dL / sl, 2) + pow(dC / sc, 2) + pow(dH / sh, 2) + rt * (dC / sc) * (dH / sh)).squareRoot()
    }
}

// MARK: - Brand ink

/// One colour rule for every surface (icon, dropdown, dashboard): keep the brand's hue and chroma and move its OKLCH
/// lightness into a band that reads on that appearance's menu bars. A near-grey brand goes near-white on dark bars and
/// graphite on light ones, so it still reads as a fill rather than as the track.
public enum BrandInk {
    /// Dark bars (white menu bar text): light, saturated fills.
    public static let darkBand = 0.72...0.80
    /// Light bars (black text): mid-dark fills that keep their colour.
    public static let lightBand = 0.50...0.60
    /// Below this OKLCH chroma a brand reads as grey.
    public static let greyChroma = 0.035
    public static let greyDark = 0.94
    public static let greyLight = 0.40

    public static func lch(_ brand: RGBA, _ appearance: Appearance) -> OKLCH {
        var c = brand.oklch
        if c.c < greyChroma {
            c.l = appearance == .dark ? greyDark : greyLight
            c.c = min(c.c, 0.012)
            return c
        }
        let band = appearance == .dark ? darkBand : lightBand
        c.l = min(max(c.l, band.lowerBound), band.upperBound)
        return c
    }

    public static func color(_ brand: RGBA, _ appearance: Appearance) -> RGBA {
        RGBA.gamutMapped(lch(brand, appearance), alpha: brand.a)
    }
}
