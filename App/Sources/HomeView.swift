import LightsKit
import SharedUI
import SwiftUI

/// Every room and zone: on or off, and how bright.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var session = ReorderSession()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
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
            .padding(Space.l)
            .animate(Motion.standard, value: session.reordering)
        }
        .scrollDisabled(session.dragging)
        .screenSurface()
        .navigationTitle("Home")
        .toolbar {
            if session.reordering {
                ReorderDone(session: session)
            } else {
                ToolbarItem(placement: .primaryAction) {
                    Button("All off", systemImage: "power") { Task { await model.perform("all off") { try await $0.allOff() } } }
                        .disabled(model.home?.groups.contains(where: \.on) != true)
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Server", systemImage: "gearshape") { model.sheet = .settings }
                }
            }
        }
        .onDisappear { session.reordering = false }
    }

    @ViewBuilder
    private func section(_ title: String, _ groups: [LightGroup], list: OrderList) -> some View {
        if !groups.isEmpty {
            ListHeader(title: title) {
                if session.reordering {
                    ReorderingMark()
                } else {
                    Text("\(groups.count(where: \.on)) on").textRole(.caption).foregroundStyle(ThemeColor.dim)
                }
            }
            ReorderStack(items: groups, layout: .cards, session: session, name: \.name, onMove: { model.reorder(list, $0) }) { group, handle in
                GroupCard(group: group, handle: handle, reordering: session.reordering)
            }
        }
    }
}

/// One room or zone: its colours, a switch and a brightness line. The name opens the room.
struct GroupCard: View {
    @Environment(AppModel.self) private var model
    var group: LightGroup
    var handle: ReorderHandle
    /// While the list is being reordered the card is only its name and a grip.
    var reordering = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            AdaptiveRow(spacing: Space.m) { stacked in
                Button { if !reordering { model.path = [group.id] } } label: {
                    AdaptiveRow(spacing: Space.m) { _ in
                        Swatch(hexes: group.colors, lit: group.on)
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(group.name).textRole(.headline).foregroundStyle(ThemeColor.text)
                            Text(group.status).textRole(.secondary).foregroundStyle(ThemeColor.dim)
                        }
                        .multilineTextAlignment(.leading)
                        if !stacked { Spacer(minLength: 0) }
                    }
                    .frame(maxWidth: stacked ? .infinity : nil, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                if reordering {
                    ReorderGrip(handle: handle)
                } else {
                    Switch(group.name, isOn: Binding(get: { group.on }, set: { model.setGroup(group.id, LightChange(on: $0)) }))
                        .disabled(group.lightIds.isEmpty)
                }
            }
            .reorderHold(handle) // not on the slider: a finger resting on it is about to dim, not to reorder
            if !reordering { level }
        }
        .cardSurface(.regular)
    }

    private var level: some View {
        HStack(spacing: Space.m) {
            GlowSlider(value: group.brightness, hexes: group.colors, lit: group.on, label: "\(group.name) brightness") {
                model.setGroup(group.id, LightChange(on: group.on ? nil : true, brightness: $0))
            }
            Text(group.on ? "\(group.brightness)%" : "Off")
                .textRole(.figureSecondary)
                .foregroundStyle(group.on ? ThemeColor.text : ThemeColor.dim)
                .frame(minWidth: Target.minimum, alignment: .trailing)
        }
    }
}
