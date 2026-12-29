import SwiftUI

/// A row's parts side by side; one under another at accessibility text sizes, where a name needs the whole width
/// to wrap between words. `stacked` says which, so a spacer that only pushes sideways can be left out.
struct AdaptiveRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    var spacing: CGFloat?
    @ViewBuilder var content: (_ stacked: Bool) -> Content

    var body: some View {
        let stacked = textSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
        layout { content(stacked) }
    }
}
