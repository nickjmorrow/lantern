import LightsKit
import SharedUI
import SwiftUI

/// Every room and zone: on or off, and how bright.
struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                StatusNotices()
                if let home = model.home {
                    if home.groups.isEmpty {
                        EmptyState("No rooms yet", systemImage: "lightbulb", message: "Rooms are made when the bridge is set up.")
                    }
                    section("Rooms", home.rooms)
                    section("Zones", home.zones)
                } else if model.link == .connecting {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, Space.xxl)
                }
            }
            .padding(Space.l)
        }
        .screenSurface()
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("All off", systemImage: "power") { Task { await model.perform("all off") { try await $0.allOff() } } }
                    .disabled(model.home?.groups.contains(where: \.on) != true)
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Server", systemImage: "gearshape") { model.sheet = .settings }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ groups: [LightGroup]) -> some View {
        if !groups.isEmpty {
            HStack {
                SectionLabel(title)
                Spacer()
                Text("\(groups.count(where: \.on)) on").textRole(.caption).foregroundStyle(ThemeColor.dim)
            }
            .padding(.top, Space.s)
            ForEach(groups) { GroupCard(group: $0) }
        }
    }
}

/// One room or zone: its colours, a switch and a brightness line. The name opens the room.
struct GroupCard: View {
    @Environment(AppModel.self) private var model
    var group: LightGroup

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.m) {
                NavigationLink(value: group.id) {
                    HStack(spacing: Space.m) {
                        Swatch(hexes: group.colors, lit: group.on)
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(group.name).textRole(.headline).foregroundStyle(ThemeColor.text)
                            Text(group.status).textRole(.secondary).foregroundStyle(ThemeColor.dim)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                Switch(group.name, isOn: Binding(get: { group.on }, set: { model.setGroup(group.id, LightChange(on: $0)) }))
                    .disabled(group.lightIds.isEmpty)
            }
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
        .cardSurface(.regular)
    }
}
