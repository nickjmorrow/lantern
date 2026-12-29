import SharedUI
import SwiftUI

// The pieces of the screens' Juice design (design/reference/screens.html) that SharedUI has no component for: the
// header with its round buttons, the glowing orb, and the fills behind a card.

/// How far a mark that isn't text grows with the text size: past this it only takes room from the names.
private enum Glyph {
    static let largest: CGFloat = 1.5
}

/// A screen under its own header: the header stays put as the page scrolls, except at accessibility text sizes,
/// where it is too tall for that and scrolls away with the page.
struct HeadedScroll<Header: View, Content: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    var scrollDisabled: Bool
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content

    var body: some View {
        let scrolls = textSize.isAccessibilitySize
        VStack(spacing: 0) {
            if !scrolls { header() }
            ScrollView {
                VStack(spacing: 0) {
                    if scrolls { header() }
                    VStack(alignment: .leading, spacing: Space.m) { content() }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.l)
                        .padding(.bottom, Space.l)
                }
            }
            .scrollDisabled(scrollDisabled)
        }
        .screenSurface()
    }
}

/// A screen's title, with a line under it and whatever acts on the whole screen at its end. At accessibility text
/// sizes the end goes under the title.
struct ScreenHeader<Accessory: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        AdaptiveRow(spacing: Space.s) { stacked in
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(title).textRole(.title).foregroundStyle(ThemeColor.text).accessibilityAddTraits(.isHeader)
                if let subtitle { Text(subtitle).textRole(.footnote).foregroundStyle(ThemeColor.dim) }
            }
            if !stacked { Spacer(minLength: 0) }
            HStack(spacing: Space.xs) { accessory() }
        }
        .frame(maxWidth: .infinity, minHeight: Target.minimum, alignment: .leading)
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
    }
}

/// A symbol in a small outlined circle, in a full-size target: the header's buttons.
struct RoundMark: View {
    var symbol: String
    @ScaledMetric(relativeTo: .body) private var unit: CGFloat = 1

    var body: some View {
        let side = Space.xxl * min(unit, Glyph.largest)
        Image(systemName: symbol)
            .textRole(.secondary, weight: .semibold)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(ThemeColor.accent)
            .frame(width: side, height: side)
            .background(ThemeColor.card, in: Circle())
            .overlay { Circle().strokeBorder(ThemeColor.line, lineWidth: 1) }
            .frame(minWidth: Target.minimum, minHeight: Target.minimum)
            .contentShape(Rectangle())
    }
}

/// A round dot glowing in the colours a room, light, scene or automation shows; a dull raised circle when off.
struct Orb: View {
    enum Size { case light, room, scene }

    var hexes: [String]
    var lit = true
    var size = Size.room
    @ScaledMetric(relativeTo: .body) private var unit: CGFloat = 1

    private var side: CGFloat {
        let points: CGFloat = switch size {
        case .light: Space.xl
        case .room: Space.xxl
        case .scene: Space.xxl + Space.xs
        }
        return points * min(unit, Glyph.largest)
    }

    var body: some View {
        let colors = lit ? Glow.colors(hexes) : []
        Group {
            if let first = colors.first {
                Circle()
                    .fill(colors.count == 1 ? AnyShapeStyle(first.gradient) : AnyShapeStyle(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)))
                    .shadow(color: first.opacity(0.55), radius: Space.s)
            } else {
                Circle().fill(ThemeColor.raised).overlay { Circle().strokeBorder(ThemeColor.line, lineWidth: 1) }
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Behind a card's content: its colours from the left, as far as the brightness. Off, the card is shaded a step
    /// toward the screen behind it instead. Put it on the content, under `.cardSurface(.rows)`.
    func roomFill(_ hexes: [String], fraction: Double, on: Bool) -> some View {
        background(alignment: .leading) {
            if on {
                GeometryReader { geo in
                    Rectangle().fill(Glow.fill(hexes))
                        .frame(width: geo.size.width * min(1, max(0, fraction)))
                        .opacity(0.14)
                }
                .accessibilityHidden(true)
            } else {
                Rectangle().fill(ThemeColor.background).opacity(0.5).accessibilityHidden(true)
            }
        }
    }
}
