import Foundation

/// Which square a channel logo needs behind it. The tablet's LogoContrast.kt is the same rule; keep them alike.
public enum LogoContrast {
    public static let lightSquare: UInt32 = 0xEDEDED
    public static let darkSquare: UInt32 = 0x1C1C1E

    /// True when almost nothing of the logo stands out from `square`: less than 5 % of what is painted
    /// reaches a contrast of 1.5 to 1 against it. `pixels` are 0xAARRGGBB, color not premultiplied.
    public static func isLost(_ pixels: [UInt32], on square: UInt32) -> Bool {
        let back = luminance(Double(square >> 16 & 0xFF), Double(square >> 8 & 0xFF), Double(square & 0xFF))
        var painted = 0.0
        var seen = 0.0
        for pixel in pixels {
            let alpha = Double(pixel >> 24 & 0xFF) / 255
            if alpha == 0 { continue }
            func mix(_ shift: UInt32) -> Double {
                Double(pixel >> shift & 0xFF) * alpha + Double(square >> shift & 0xFF) * (1 - alpha)
            }
            let front = luminance(mix(16), mix(8), mix(0))
            painted += alpha
            if (max(front, back) + 0.05) / (min(front, back) + 0.05) >= 1.5 { seen += alpha }
        }
        return painted > 0 && seen < painted * 0.05
    }

    private static func luminance(_ red: Double, _ green: Double, _ blue: Double) -> Double {
        func linear(_ value: Double) -> Double {
            let c = value / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
