import LightsKit
import SharedUI
import SwiftUI

/// Every room and zone: on or off, and how bright.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var session = ReorderSession()

    var body: some View {
        HeadedScroll(scrollDisabled: session.dragging) {
            header
        } content: {
            StatusNotices()
            if let home = model.home {
                if home.groups.isEmpty {
                    EmptyState("No rooms yet", systemImage: "lightbulb", message: "Rooms are made when the bridge is set up.")
                }
                section("Rooms", home.rooms, list: .rooms)
                section("Zones", home.zones, list: .zones)
            } else if model.link == .connecting {
                ProgressView().frame(maxWidth: .infinity).padding(.top, Space.xxl)
            }
        }
        .animate(Motion.standard, value: session.reordering)
        .navigationTitle("Home")
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
        #endif
            .onDisappear { session.reordering = false }
    }

    private var header: some View {
        ScreenHeader(title: "Home") {
            if session.reordering {
                ReorderDoneButton(session: session)
            } else {
                Button { model.sheet = .settings } label: { RoundMark(symbol: "gearshape") }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("Server")
                allOff
            }
        }
    }

    private var allOff: some View {
        let anyOn = model.home?.groups.contains(where: \.on) == true
        return Button { Task { await model.perform("all off") { try await $0.allOff() } } } label: {
            Chip("All off", tone: .accent).outlined()
                .frame(minWidth: Target.minimum, minHeight: Target.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!anyOn)
        .opacity(anyOn ? 1 : 0.45)
    }

    @ViewBuilder
    private func section(_ title: String, _ groups: [LightGroup], list: OrderList) -> some View {
        if !groups.isEmpty {
            ListHeader(title: title) {
                if session.reordering { ReorderingMark() }
            }
            ReorderStack(items: groups, layout: .cards, session: session, name: \.name, onMove: { model.reorder(list, $0) }) { group, handle in
                GroupCard(group: group, handle: handle, reordering: session.reordering)
            }
        }
    }
}

/// One room or zone: an orb in its colours, a switch and, when it is on, a slim dimmer, over a fill as far as the
/// brightness. The name opens the room.
struct GroupCard: View {
    @Environment(AppModel.self) private var model
    var group: LightGroup
    var handle: ReorderHandle
    /// While the list is being reordered the card is only its name and a grip.
    var reordering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AdaptiveRow(spacing: Space.m) { stacked in
                Button { if !reordering { model.path = [group.id] } } label: {
                    AdaptiveRow(spacing: Space.m) { _ in
                        Orb(hexes: group.colors, lit: group.on)
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(group.name).textRole(.callout, weight: .medium).foregroundStyle(group.on ? ThemeColor.text : ThemeColor.dim)
                            Text(group.status).textRole(.footnote).foregroundStyle(ThemeColor.dim)
                        }
                        .multilineTextAlignment(.leading)
                        if !stacked { Spacer(minLength: 0) }
                    }
                    .frame(maxWidth: stacked ? .infinity : nil, minHeight: Target.minimum, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                if reordering {
                    ReorderGrip(handle: handle)
                } else {
                    HStack(spacing: Space.m) {
                        Text(group.on ? "\(group.brightness)%" : "Off")
                            .textRole(.figureFootnote)
                            .foregroundStyle(group.on ? ThemeColor.text : ThemeColor.dim)
                        if stacked { Spacer(minLength: 0) }
                        Switch(group.name, isOn: Binding(get: { group.on }, set: { model.setGroup(group.id, LightChange(on: $0)) }))
                            .disabled(group.lightIds.isEmpty)
                    }
                }
            }
            .reorderHold(handle) // not on the slider: a finger resting on it is about to dim, not to reorder
            if dimmer {
                GlowSlider(value: group.brightness, hexes: group.colors, lit: true, label: "\(group.name) brightness") {
                    model.setGroup(group.id, LightChange(brightness: $0))
                }
                .padding(.top, -Space.xs)
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.top, Space.s)
        .padding(.bottom, dimmer ? 0 : Space.s)
        .roomFill(group.colors, fraction: Double(group.brightness) / 100, on: group.on)
        .cardSurface(.rows)
    }

    private var dimmer: Bool { group.on && !reordering }
}
