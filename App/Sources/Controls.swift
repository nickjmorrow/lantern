import LightsKit
import SharedUI
import SwiftUI

/// The colours lights are showing, as a fill. These are data from the bridge, not theme colours.
enum Glow {
    static func colors(_ hexes: [String]) -> [Color] { hexes.compactMap { RGB(hex: $0)?.color } }

    /// One colour as it is, several as a sweep from the first to the last, none as the theme's faint.
    static func fill(_ hexes: [String], lit: Bool = true) -> AnyShapeStyle {
        let found = colors(hexes)
        guard lit, let first = found.first else { return AnyShapeStyle(ThemeColor.faint) }
        if found.count == 1 { return AnyShapeStyle(first) }
        return AnyShapeStyle(LinearGradient(colors: found, startPoint: .leading, endPoint: .trailing))
    }

    static let hueStops = stride(from: 0.0, through: 1.0, by: 1.0 / 12).map { LightColor.hex(hue: $0) }

    static func kelvinStops(_ range: ClosedRange<Int>) -> [String] {
        stride(from: 0.0, through: 1.0, by: 0.25).map { LightColor.hex(kelvin: LightColor.kelvin(at: $0, in: range)) }
    }
}

/// A small tile in the colours a room, light or scene shows.
struct Swatch: View {
    var hexes: [String]
    var lit = true
    var round = false
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 30

    var body: some View {
        let shape = round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
        shape.fill(Glow.fill(hexes, lit: lit))
            .overlay { shape.stroke(ThemeColor.line, lineWidth: 1) }
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

/// Brightness, drawn in the light's own colours: the filled part of the track is what the room is showing.
/// `tall` is the big bar at the top of a room; otherwise a line with a thumb.
struct GlowSlider: View {
    var value: Int
    var hexes: [String]
    var lit: Bool
    var tall = false
    var label: String
    var onChange: (Int) -> Void

    private var fraction: Double { Double(min(100, max(1, value))) / 100 }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                trackShape.fill(ThemeColor.field).frame(height: tall ? nil : line)
                trackShape.fill(Glow.fill(hexes, lit: lit)).frame(height: tall ? nil : line)
                    .mask(alignment: .leading) { Rectangle().frame(width: tall ? max(thumb, width * fraction) : thumb / 2 + (width - thumb) * fraction) }
                if tall {
                    Image(systemName: lit ? "sun.max.fill" : "sun.max")
                        .foregroundStyle(lit ? ThemeColor.background : ThemeColor.dim)
                        .padding(.leading, Space.m)
                        .accessibilityHidden(true)
                } else {
                    Circle().fill(lit ? ThemeColor.text : ThemeColor.dim)
                        .frame(width: thumb, height: thumb)
                        .offset(x: (width - thumb) * fraction)
                        .shadow(color: ThemeOverlay.shadowColor, radius: Space.xxs, y: 1)
                }
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .sidewaysDrag { x in onChange(min(100, max(1, Int((x / max(1, width) * 100).rounded())))) }
        }
        .frame(height: tall ? Target.minimum : thumb + Space.s)
        .animate(Motion.press, value: lit)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { Double(value) }, set: { onChange(Int($0)) }), in: 1...100, step: 1) { Text(label) }
        }
    }

    private var thumb: CGFloat { tall ? Space.xl : Space.l }

    private var line: CGFloat { Space.xs + Space.xxs }

    private var trackShape: AnyShape {
        tall ? AnyShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)) : AnyShape(Capsule())
    }
}

/// A strip of colour with a thumb on it: white temperature, hue or strength.
struct ToneStrip: View {
    var label: String
    var stops: [String]
    var fraction: Double
    var onChange: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let side = geo.size.height
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(LinearGradient(colors: Glow.colors(stops), startPoint: .leading, endPoint: .trailing))
                Circle().strokeBorder(ThemeColor.text, lineWidth: Space.xs)
                    .background(Circle().fill(ThemeColor.background).padding(Space.xxs))
                    .frame(width: side, height: side)
                    .offset(x: (width - side) * min(1, max(0, fraction)))
                    .shadow(color: ThemeOverlay.shadowColor, radius: Space.xxs, y: 1)
            }
            .contentShape(Rectangle())
            .sidewaysDrag { x in onChange(min(1, max(0, (x - side / 2) / max(1, width - side)))) }
        }
        .frame(height: Space.xxl)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { fraction }, set: onChange), in: 0...1, step: 0.05) { Text(label) }
        }
    }
}

/// White or colour for a room, a light or a light in a scene. It keeps its own thumbs, so what the bridge reports
/// back mid-drag never moves them.
struct TonePicker: View {
    enum Mode: String { case white, colour }

    var canColor: Bool
    var canTemperature: Bool
    var kelvinRange: ClosedRange<Int>
    var onPick: (LightChange) -> Void

    @State private var mode: Mode
    @State private var warmth: Double
    @State private var hue: Double
    @State private var strength = 1.0

    init(canColor: Bool, canTemperature: Bool, kelvinMin: Int?, kelvinMax: Int?, hex: String?, kelvin: Int?, onPick: @escaping (LightChange) -> Void) {
        self.canColor = canColor
        self.canTemperature = canTemperature
        let low = kelvinMin ?? LightColor.kelvinRange.lowerBound
        let range = low...max(low, kelvinMax ?? LightColor.kelvinRange.upperBound)
        kelvinRange = range
        self.onPick = onPick
        let showsColour = canColor && (kelvin == nil || !canTemperature) && hex.flatMap(LightColor.hue(ofHex:)) != nil
        _mode = State(initialValue: showsColour || !canTemperature ? .colour : .white)
        _warmth = State(initialValue: LightColor.fraction(ofKelvin: kelvin ?? 2700, in: range))
        _hue = State(initialValue: hex.flatMap(LightColor.hue(ofHex:)) ?? 0.08)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if canColor, canTemperature {
                SegmentedPill("Light", selection: $mode, options: [.white, .colour]) { $0 == .white ? "White" : "Colour" }
            }
            if mode == .white, canTemperature {
                ToneStrip(label: "Warmth", stops: Glow.kelvinStops(kelvinRange), fraction: warmth) { new in
                    warmth = new
                    onPick(LightChange(kelvin: kelvin))
                }
                HStack {
                    Text("Warm")
                    Spacer()
                    Text("\(kelvin) K").textRole(.figureSmall).foregroundStyle(ThemeColor.text)
                    Spacer()
                    Text("Cool")
                }
                .textRole(.caption)
                .foregroundStyle(ThemeColor.dim)
            } else if canColor {
                ToneStrip(label: "Colour", stops: Glow.hueStops, fraction: hue) { new in
                    hue = new
                    onPick(LightChange(color: colour))
                }
                ToneStrip(label: "Strength", stops: [LightColor.hex(hue: hue, saturation: 0.15), LightColor.hex(hue: hue)], fraction: (strength - 0.15) / 0.85) { new in
                    strength = 0.15 + new * 0.85
                    onPick(LightChange(color: colour))
                }
            }
        }
    }

    private var kelvin: Int { LightColor.kelvin(at: warmth, in: kelvinRange) }
    private var colour: String { LightColor.hex(hue: hue, saturation: strength) }
}

/// The themed switch with its name for VoiceOver only: the row beside it already says what it switches.
struct Switch: View {
    var name: String
    @Binding var isOn: Bool

    init(_ name: String, isOn: Binding<Bool>) {
        self.name = name
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) { EmptyView() }
            .toggleStyle(.themed)
            .fixedSize()
            .accessibilityLabel(name)
    }
}

/// A drag that counts only when it starts sideways. It runs alongside the page's own scrolling, so a scroll that
/// begins on a slider moves the page and leaves the slider (and the lights) alone.
private struct SidewaysDrag: ViewModifier {
    var onMove: (CGFloat) -> Void
    @State private var sideways: Bool?

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 6)
                .onChanged { drag in
                    if sideways == nil { sideways = abs(drag.translation.width) > abs(drag.translation.height) }
                    if sideways == true { onMove(drag.location.x) }
                }
                .onEnded { _ in sideways = nil }
        )
    }
}

extension View {
    func sidewaysDrag(_ onMove: @escaping (CGFloat) -> Void) -> some View { modifier(SidewaysDrag(onMove: onMove)) }
}
