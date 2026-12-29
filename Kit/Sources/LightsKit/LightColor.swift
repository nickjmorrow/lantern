import Foundation

/// Colours a light can be asked for, as the hex the server takes and the screen draws.
public enum LightColor {
    public static let kelvinRange = 2000...6500

    static func hex(_ r: Double, _ g: Double, _ b: Double) -> String {
        let parts = [r, g, b].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", parts[0], parts[1], parts[2])
    }

    /// A fully saturated colour for a hue from 0 to 1 (red, through green and blue, back to red), softened toward
    /// white by `1 - saturation`.
    public static func hex(hue: Double, saturation: Double = 1) -> String {
        let h = (hue - hue.rounded(.down)) * 6
        let x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
        let rgb: (Double, Double, Double) = switch Int(h) {
        case 0: (1, x, 0)
        case 1: (x, 1, 0)
        case 2: (0, 1, x)
        case 3: (0, x, 1)
        case 4: (x, 0, 1)
        default: (1, 0, x)
        }
        let wash = 1 - min(1, max(0, saturation))
        return hex(rgb.0 + (1 - rgb.0) * wash, rgb.1 + (1 - rgb.1) * wash, rgb.2 + (1 - rgb.2) * wash)
    }

    /// The hue (0 to 1) of a hex colour, or nil for a grey or something that isn't a hex.
    public static func hue(ofHex text: String) -> Double? {
        let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255, g = Double((value >> 8) & 0xFF) / 255, b = Double(value & 0xFF) / 255
        let top = max(r, g, b), spread = top - min(r, g, b)
        guard spread > 0.02 else { return nil }
        let sixth: Double = if top == r { ((g - b) / spread).truncatingRemainder(dividingBy: 6) } else if top == g { (b - r) / spread + 2 } else { (r - g) / spread + 4 }
        return (sixth < 0 ? sixth + 6 : sixth) / 6
    }

    /// A white temperature as a screen colour (the same fit to the black-body curve the server uses).
    public static func hex(kelvin: Int) -> String {
        let t = Double(min(40000, max(1000, kelvin))) / 100
        if t <= 66 {
            let g = 99.4708025861 * log(t) - 161.1195681661
            let b = t <= 19 ? 0 : 138.5177312231 * log(t - 10) - 305.0447927307
            return hex(1, g / 255, b / 255)
        }
        let r = 329.698727446 * pow(t - 60, -0.1332047592)
        let g = 288.1221695283 * pow(t - 60, -0.0755148492)
        return hex(r / 255, g / 255, 1)
    }

    /// The kelvin a point along a warm-to-cool strip stands for, rounded to 50, and back.
    public static func kelvin(at fraction: Double, in range: ClosedRange<Int>) -> Int {
        let raw = Double(range.lowerBound) + min(1, max(0, fraction)) * Double(range.upperBound - range.lowerBound)
        return Int((raw / 50).rounded()) * 50
    }

    public static func fraction(ofKelvin kelvin: Int, in range: ClosedRange<Int>) -> Double {
        guard range.upperBound > range.lowerBound else { return 0 }
        return min(1, max(0, Double(kelvin - range.lowerBound) / Double(range.upperBound - range.lowerBound)))
    }
}
