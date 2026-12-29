import LightsKit
import SharedUI
import SwiftUI

/// One room or zone: brightness, white or colour, its scenes and each light.
struct RoomView: View {
    @Environment(AppModel.self) private var model
    var groupID: String
    @State private var deleting: LightScene?
    @State private var session = ReorderSession()
    @Environment(\.dynamicTypeSize) private var textSize

    /// Three scene tiles across; fewer at accessibility text sizes, so a name like "Concentrate" shows in full.
    private var sceneColumns: Int {
        if textSize >= .accessibility3 { return 1 }
        return textSize.isAccessibilitySize ? 2 : 3
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                StatusNotices()
                if let home = model.home, let group = home.group(groupID) {
                    // Kept in place while reordering, so nothing jumps under the finger; only set aside.
                    Group {
                        level(group, scene: home.scenes(in: group.id).first(where: \.active))
                        if group.canColor || group.canTemperature {
                            tone(group, lights: home.lights(in: group)).cardSurface(.regular)
                        }
                    }
                    .disabled(session.reordering)
                    .opacity(session.reordering ? 0.4 : 1)
                    scenes(home.scenes(in: group.id), group: group)
                    lights(home.lights(in: group), group: group)
                } else if model.home != nil {
                    EmptyState("This room is gone", systemImage: "questionmark.circle", message: "It was removed from the bridge.")
                }
            }
            .padding(Space.l)
            .animate(Motion.standard, value: session.reordering)
        }
        .scrollDisabled(session.dragging)
        .screenSurface()
        .navigationTitle(model.home?.group(groupID)?.name ?? "")
        .toolbar { if session.reordering { ReorderDone(session: session) } }
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .confirmationDialog("Delete \(deleting?.name ?? "this scene")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete scene", role: .destructive) {
                    if let scene = deleting { Task { await model.perform("delete scene") { try await $0.deleteScene(scene.id) } } }
                }
            } message: {
                Text("Schedules that use it will have nothing to switch on.")
            }
    }

    private func level(_ group: LightGroup, scene: LightScene?) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(group.on ? "\(group.brightness)%" : "Off").textRole(.figureLarge).foregroundStyle(ThemeColor.text)
                    Text([scene?.name, group.on ? group.status : nil].compactMap(\.self).joined(separator: " · "))
                        .textRole(.secondary)
                        .foregroundStyle(ThemeColor.dim)
                }
                Spacer()
                Switch(group.name, isOn: Binding(get: { group.on }, set: { model.setGroup(group.id, LightChange(on: $0)) }))
            }
            GlowSlider(value: group.brightness, hexes: group.colors, lit: group.on, tall: true, label: "Brightness") {
                model.setGroup(group.id, LightChange(on: group.on ? nil : true, brightness: $0))
            }
        }
        .cardSurface(.regular)
    }

    private func tone(_ group: LightGroup, lights: [Light]) -> some View {
        let lead = lights.first(where: \.on) ?? lights.first
        return TonePicker(canColor: group.canColor, canTemperature: group.canTemperature, kelvinMin: group.kelvinMin, kelvinMax: group.kelvinMax,
                          hex: lead?.hex, kelvin: lead?.kelvin) { change in
            model.setGroup(group.id, group.on ? change : LightChange(on: true).merging(change))
        }
        .id(group.id)
    }

    @ViewBuilder
    private func scenes(_ scenes: [LightScene], group: LightGroup) -> some View {
        label("Scenes", count: scenes.count)
        ReorderStack(items: scenes, layout: .grid(columns: sceneColumns), session: session, name: \.name, onMove: { model.reorder(.scenes(groupId: group.id), $0) }) { scene, handle in
            // Scenes are the one list where a hold opens a menu (his pick, 28 Dec); "Reorder" is its first item.
            // Once reordering, a tile lifts almost at once and a tap does nothing.
            let tile = Button { if !session.reordering, !session.justTouched { Task { await model.recall(scene) } } } label: {
                SceneTile(name: scene.name, hexes: scene.colors, active: scene.active, reordering: session.reordering)
            }
            .buttonStyle(.pressable)
            .accessibilityAddTraits(scene.active ? .isSelected : [])
            .accessibilityAction(named: "Move earlier") { handle.nudge(-1) }
            .accessibilityAction(named: "Move later") { handle.nudge(1) }
            if session.reordering {
                tile.reorderHold(handle, after: ReorderSession.liftSeconds)
            } else {
                tile
                #if os(macOS)
                    .reorderHold(handle) // a right-click opens the menu there, so a hold is free
                #endif
                    .contextMenu {
                    Button("Reorder", systemImage: "arrow.up.arrow.down") { session.reordering = true }
                    Button("Edit", systemImage: "slider.horizontal.3") { model.sheet = .editScene(scene) }
                    Button("Save how the room looks now", systemImage: "camera") {
                        Task { await model.perform("update scene") { try await $0.updateScene(scene.id, saveCurrent: true) } }
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = scene }
                }
            }
        } tail: {
            Button { model.sheet = .newScene(groupID: group.id) } label: { SceneTile(name: "New scene", hexes: [], active: false, symbol: "plus") }
                .buttonStyle(.pressable)
                .disabled(group.lightIds.isEmpty)
        }
        if session.reordering, !scenes.isEmpty {
            Text("Drag a scene to move it.").textRole(.footnote).foregroundStyle(ThemeColor.dim)
        }
    }

    @ViewBuilder
    private func lights(_ lights: [Light], group: LightGroup) -> some View {
        if !lights.isEmpty {
            label("Lights", count: lights.count)
            ReorderStack(items: lights, layout: .rows, session: session, name: \.name, onMove: { model.reorder(.lights(groupId: group.id), $0) }) { light, handle in
                LightRow(light: light, handle: handle, reordering: session.reordering)
            }
        }
    }

    private func label(_ title: String, count: Int) -> some View {
        ListHeader(title: title, count: count) {
            if session.reordering { ReorderingMark() }
        }
    }
}

/// A scene as a dot of its colours over its name; the one that is on has the accent around it.
struct SceneTile: View {
    var name: String
    var hexes: [String]
    var active: Bool
    var symbol: String?
    var reordering = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(spacing: Space.s) {
            if let symbol {
                Image(systemName: symbol).textRole(.headline).foregroundStyle(ThemeColor.accent)
                    .frame(width: Space.xxl, height: Space.xxl)
                    .background(ThemeColor.field, in: Circle())
            } else {
                Circle().fill(Glow.fill(hexes)).frame(width: Space.xxl, height: Space.xxl)
                    .overlay { if active { Circle().strokeBorder(ThemeColor.accent, lineWidth: Space.xxs).padding(-Space.xs) } }
            }
            Text(name).textRole(.caption, weight: .semibold).lineLimit(textSize.isAccessibilitySize ? 2 : 1).multilineTextAlignment(.center)
                .foregroundStyle(symbol == nil ? ThemeColor.text : ThemeColor.accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.m)
        .padding(.horizontal, Space.xs)
        .background(active ? AnyShapeStyle(ThemeColor.raised) : AnyShapeStyle(ThemeColor.card), in: .rect(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(active ? AnyShapeStyle(ThemeColor.accent) : AnyShapeStyle(ThemeColor.line), lineWidth: 1)
        }
        .overlay(alignment: .topTrailing) {
            if reordering {
                Image(systemName: "line.3.horizontal").textRole(.caption).foregroundStyle(ThemeColor.dim).padding(Space.s).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }
}

/// A light in a room: a switch and a brightness line. Its swatch opens white and colour.
struct LightRow: View {
    @Environment(AppModel.self) private var model
    var light: Light
    /// In a room's list, where it can be reordered; nil on the light's own sheet.
    var handle: ReorderHandle?
    var reordering = false

    var body: some View {
        ListRowFrame {
            VStack(spacing: Space.s) {
                AdaptiveRow(spacing: Space.m) { stacked in
                    Button { if !reordering { model.sheet = .light(light.id) } } label: {
                        AdaptiveRow(spacing: Space.m) { _ in
                            Swatch(hexes: [light.hex], lit: light.on && light.reachable, round: true)
                            VStack(alignment: .leading, spacing: Space.xxs) {
                                Text(light.name).textRole(.body).foregroundStyle(ThemeColor.text)
                                if !light.reachable { Text("Not reachable").textRole(.caption).foregroundStyle(ThemeColor.warning) }
                            }
                            .multilineTextAlignment(.leading)
                            if !stacked { Spacer(minLength: 0) }
                        }
                        .frame(maxWidth: stacked ? .infinity : nil, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .accessibilityHint(reordering ? "" : "Opens white and colour")
                    if reordering, let handle {
                        ReorderGrip(handle: handle)
                    } else {
                        Switch(light.name, isOn: Binding(get: { light.on }, set: { model.setLight(light.id, LightChange(on: $0)) }))
                    }
                }
                .reorderHold(handle)
                if light.canDim, !reordering {
                    GlowSlider(value: light.brightness, hexes: [light.hex], lit: light.on, label: "\(light.name) brightness") {
                        model.setLight(light.id, LightChange(on: light.on ? nil : true, brightness: $0))
                    }
                }
            }
        }
        .disabled(!light.reachable && !reordering)
    }
}

/// One light on its own: brightness, and white or colour where it has them.
struct LightView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var lightID: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                StatusNotices()
                if let light = model.home?.light(lightID) {
                    RowGroup { LightRow(light: light) }
                    if light.canColor || light.canTemperature {
                        TonePicker(canColor: light.canColor, canTemperature: light.canTemperature, kelvinMin: light.kelvinMin, kelvinMax: light.kelvinMax,
                                   hex: light.hex, kelvin: light.kelvin) { change in
                            model.setLight(light.id, light.on ? change : LightChange(on: true).merging(change))
                        }
                        .cardSurface(.regular)
                    } else {
                        Text(light.canDim ? "This light dims but has one white." : "This light only switches on and off.")
                            .textRole(.footnote)
                            .foregroundStyle(ThemeColor.dim)
                    }
                }
            }
            .padding(Space.l)
        }
        .navigationTitle(model.home?.light(lightID)?.name ?? "Light")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
    }
}
