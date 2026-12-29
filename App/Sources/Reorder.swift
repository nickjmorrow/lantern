import LightsKit
import SharedUI
import SwiftUI

/// One screen's reorder mode: on from a press-and-hold on any item until "Done".
@MainActor @Observable
final class ReorderSession {
    /// How long a press must be held to start.
    static let holdSeconds = 0.4
    /// Once reordering, an item with no grip of its own lifts after this much.
    static let liftSeconds = 0.12

    var reordering = false
    /// An item is under the finger: the page must not scroll.
    var dragging = false
    /// When a finger last held or moved an item. Lifting it is not a tap on what it was holding.
    @ObservationIgnored var touched = Date.distantPast
    var justTouched: Bool { Date().timeIntervalSince(touched) < 0.5 }

    init() {
        #if DEBUG
        reordering = UserDefaults.standard.bool(forKey: "reorder") // `-reorder YES`: drawn in reorder mode, for a picture
        #endif
    }
}

/// How a list he can reorder is laid out.
enum ReorderLayout {
    /// Cards one under another.
    case cards
    /// Rows in one card, with a hairline between them.
    case rows
    case grid(columns: Int)
}

/// What a row needs to take part: `.reorderHold(handle)` on the part that starts it, `ReorderGrip` to drag by.
struct ReorderHandle {
    var name: String
    var space: Namespace.ID
    var start: () -> Void
    var move: (CGPoint) -> Void
    var drop: () -> Void
    /// One place earlier (-1) or later (1), for VoiceOver and the keyboard.
    var nudge: (Int) -> Void
}

/// A list in his own order. Press and hold an item to start; drag it by any part, or by its grip; "Done" ends it.
/// While one is dragged a copy follows the finger and a dashed slot shows where it will land.
struct ReorderStack<Item: Identifiable, Row: View, Tail: View>: View where Item.ID == String {
    var items: [Item]
    var layout: ReorderLayout
    var session: ReorderSession
    var name: (Item) -> String
    var onMove: ([String]) -> Void
    @ViewBuilder var row: (Item, ReorderHandle) -> Row
    @ViewBuilder var tail: () -> Tail

    /// The order while a drag is under way; nil when the list is as the model has it.
    @State private var order: [String]?
    @State private var lifted: String?
    @State private var finger = CGPoint.zero
    /// From the lifted item's corner to the finger.
    @State private var grab: CGSize?
    /// Where each place in the list is drawn, by its number.
    @State private var slots: [Int: CGRect] = [:]
    @Namespace private var space

    private var shown: [Item] {
        guard let order else { return items }
        let place = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
        return items.enumerated().sorted { (place[$0.element.id] ?? Int.max, $0.offset) < (place[$1.element.id] ?? Int.max, $1.offset) }.map(\.element)
    }

    var body: some View {
        let shown = shown
        container(shown)
            .coordinateSpace(.named(space))
            .overlay(alignment: .topLeading) { floating(shown) }
            .animate(Motion.settle, value: shown.map(\.id))
            .sensoryFeedback(.selection, trigger: order)
            .onChange(of: session.reordering) { if !session.reordering { drop() } }
    }

    @ViewBuilder
    private func container(_ shown: [Item]) -> some View {
        switch layout {
        case .cards:
            VStack(spacing: Space.m) { places(shown, separated: false) }
        case .rows:
            VStack(spacing: 0) { places(shown, separated: true) }.cardSurface(.rows)
        case let .grid(columns):
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s), count: columns), spacing: Space.s) {
                places(shown, separated: false)
                if !session.reordering { tail() }
            }
        }
    }

    private func places(_ shown: [Item], separated: Bool) -> some View {
        ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
            if separated, index > 0 { RowSeparator() }
            row(item, handle(item, shown))
                .opacity(lifted == item.id ? 0 : 1)
                .overlay { if lifted == item.id { slotMark } }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { slots[index] = $0 }
        }
    }

    /// Where the lifted item will land.
    private var slotMark: some View {
        RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
            .strokeBorder(ThemeColor.accent, style: StrokeStyle(lineWidth: 1, dash: [Space.xs, Space.xs]))
            .background(ThemeColor.accent.soft(), in: .rect(cornerRadius: Radius.card, style: .continuous))
            .accessibilityHidden(true)
    }

    /// The lifted item, under the finger.
    @ViewBuilder
    private func floating(_ shown: [Item]) -> some View {
        if let lifted, let index = shown.firstIndex(where: { $0.id == lifted }), let slot = slots[index] {
            let grab = grab ?? CGSize(width: slot.width / 2, height: slot.height / 2)
            row(shown[index], handle(shown[index], shown))
                .frame(width: slot.width, height: slot.height)
                .background(ThemeColor.raised, in: .rect(cornerRadius: Radius.card, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(ThemeColor.accent, lineWidth: 1) }
                .shadow(color: ThemeOverlay.shadowColor, radius: Space.m, y: Space.xs)
                .offset(x: finger.x - min(grab.width, slot.width), y: finger.y - min(grab.height, slot.height))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func handle(_ item: Item, _ shown: [Item]) -> ReorderHandle {
        let ids = shown.map(\.id)
        return ReorderHandle(name: name(item), space: space, start: { session.reordering = true }, move: { lift(item.id, ids, at: $0) }, drop: drop) { step in
            guard let index = ids.firstIndex(of: item.id), ids.indices.contains(index + step) else { return }
            onMove(Ordering.moved(ids, from: [index], to: step > 0 ? index + 2 : index - 1))
        }
    }

    private func lift(_ id: String, _ ids: [String], at point: CGPoint) {
        session.reordering = true
        session.dragging = true
        session.touched = Date()
        finger = point
        if lifted != id {
            lifted = id
            order = ids
            grab = nil
        }
        guard let index = ids.firstIndex(of: id), let slot = slots[index] else { return }
        if grab == nil { grab = CGSize(width: point.x - slot.minX, height: point.y - slot.minY) }
        let nearest = slots.filter { ids.indices.contains($0.key) }.min { distance($0.value, point) < distance($1.value, point) }
        if let target = nearest?.key, target != index { order = Ordering.moved(ids, from: [index], to: target > index ? target + 1 : target) }
    }

    private func distance(_ slot: CGRect, _ point: CGPoint) -> CGFloat { hypot(slot.midX - point.x, slot.midY - point.y) }

    private func drop() {
        if lifted != nil { session.touched = Date() }
        session.dragging = false
        if let order, order != items.map(\.id) { onMove(order) }
        lifted = nil
        order = nil
        grab = nil
    }
}

extension ReorderStack where Tail == EmptyView {
    init(items: [Item], layout: ReorderLayout, session: ReorderSession, name: @escaping (Item) -> String, onMove: @escaping ([String]) -> Void,
         @ViewBuilder row: @escaping (Item, ReorderHandle) -> Row) {
        self.init(items: items, layout: layout, session: session, name: name, onMove: onMove, row: row) { EmptyView() }
    }
}

extension View {
    /// A press held on this starts reorder mode; the same finger can then drag the item.
    @ViewBuilder
    func reorderHold(_ handle: ReorderHandle?) -> some View {
        if let handle { reorderHold(handle) } else { self }
    }

    func reorderHold(_ handle: ReorderHandle, after seconds: Double = ReorderSession.holdSeconds) -> some View {
        #if os(iOS)
        // UIKit's own long press: it lets the page scroll until it has begun, which a SwiftUI drag here would not.
        return gesture(HoldThenDrag(handle: handle, seconds: seconds))
            .accessibilityAction(named: "Reorder") { handle.start() }
        #else
        return simultaneousGesture(
            LongPressGesture(minimumDuration: seconds)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(handle.space)))
                .onChanged { value in
                    guard case let .second(true, drag) = value else { return }
                    if let drag { handle.move(drag.location) } else { handle.start() }
                }
                .onEnded { _ in handle.drop() }
        )
        .accessibilityAction(named: "Reorder") { handle.start() }
        #endif
    }
}

#if os(iOS)
private struct HoldThenDrag: UIGestureRecognizerRepresentable {
    var handle: ReorderHandle
    var seconds: Double

    /// Lets the press run beside the buttons and switches under it, which would otherwise take the touch first.
    final class Beside: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Beside { Beside() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = seconds
        press.delegate = context.coordinator
        return press
    }

    func updateUIGestureRecognizer(_ press: UILongPressGestureRecognizer, context _: Context) {
        press.minimumPressDuration = seconds
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        switch press.state {
        case .began, .changed: handle.move(context.converter.location(in: .named(handle.space)))
        case .ended, .cancelled, .failed: handle.drop()
        default: break
        }
    }
}
#endif

/// The three lines at the end of an item in reorder mode: drag by it at once, without holding first.
struct ReorderGrip: View {
    var handle: ReorderHandle

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .textRole(.headline)
            .foregroundStyle(ThemeColor.dim)
            .frame(width: Target.minimum, height: Target.minimum)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(handle.space))
                    .onChanged { handle.move($0.location) }
                    .onEnded { _ in handle.drop() }
            )
            .accessibilityElement()
            .accessibilityLabel("Reorder \(handle.name)")
            .accessibilityHint("Drag to move it")
            .accessibilityAction(named: "Move up") { handle.nudge(-1) }
            .accessibilityAction(named: "Move down") { handle.nudge(1) }
    }
}

/// A list's label with something at its end; at accessibility text sizes that goes under it, so it shows in full.
struct ListHeader<Accessory: View>: View {
    var title: String
    var count: Int?
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        AdaptiveRow { stacked in
            SectionLabel(title, count: count)
            if !stacked { Spacer() }
            accessory()
        }
        .padding(.top, Space.s)
    }
}

/// "Reordering", beside the label of a list in reorder mode.
struct ReorderingMark: View {
    var body: some View { Chip("Reordering", tone: .accent) }
}

/// "Done" in the bar while a screen is in reorder mode.
struct ReorderDone: ToolbarContent {
    var session: ReorderSession

    var body: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { session.reordering = false }
                .fontWeight(.semibold)
                .keyboardShortcut(.defaultAction)
                .accessibilityHint("Leaves reorder mode")
        }
    }
}
