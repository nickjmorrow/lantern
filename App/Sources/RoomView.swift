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

    /// Two scene tiles across; one at accessibility text sizes, so a name like "Concentrate" shows in full.
    private var sceneColumns: Int { textSize.isAccessibilitySize ? 1 : 2 }

    var body: some View {
        HeadedScroll(scrollDisabled: session.dragging) {
            if let group = model.home?.group(groupID) { header(group) }
        } content: {
            StatusNotices()
            if let home = model.home, let group = home.group(groupID) {
                // Kept in place while reordering, so nothing jumps under the finger; only set aside.
                level(group, lights: home.lights(in: group), scene: home.scenes(in: group.id).first(where: \.active))
                    .disabled(session.reordering)
                    .opacity(session.reordering ? 0.4 : 1)
                scenes(home.scenes(in: group.id), group: group)
                lights(home.lights(in: group), group: group)
            } else if model.home != nil {
                EmptyState("This room is gone", systemImage: "questionmark.circle", message: "It was removed from the bridge.")
            }
        }
        .animate(Motion.standard, value: session.reordering)
        .navigationTitle(model.home?.group(groupID)?.name ?? "")
        .toolbar { if session.reordering { ReorderDone(session: session) } }
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(removing: .title) // the header under the bar says it
        #endif
            .confirmationDialog("Delete \(deleting?.name ?? "this scene")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete scene", role: .destructive) {
                    if let scene = deleting { Task { await model.perform("delete scene") { try await $0.deleteScene(scene.id) } } }
                }
            } message: {
                Text("Schedules that use it will have nothing to switch on.")
            }
    }

    private func header(_ group: LightGroup) -> some View {
        ScreenHeader(title: group.name, subtitle: group.status) {
            Switch(group.name, isOn: Binding(get: { group.on }, set: { model.setGroup(group.id, LightChange(on: $0)) }))
                .disabled(session.reordering || group.lightIds.isEmpty)
        }
    }

    /// Brightness, and white or colour where the room has them, in one card.
    private func level(_ group: LightGroup, lights: [Light], scene: LightScene?) -> some View {
        let lead = lights.first(where: \.on) ?? lights.first
        let tunable = group.canColor || group.canTemperature
        let showing = group.on ? [tunable ? lead.map { $0.kelvin == nil ? "Colour" : "White" } : nil, scene?.name].compactMap(\.self) : []
        return VStack(alignment: .leading, spacing: Space.s) {
            AdaptiveRow { stacked in
                Text(group.on ? "\(group.brightness)%" : "Off").textRole(.figureLarge).foregroundStyle(ThemeColor.text)
                if !stacked { Spacer() }
                Text(showing.joined(separator: " · ")).textRole(.footnote).foregroundStyle(ThemeColor.dim)
            }
            GlowSlider(value: group.brightness, hexes: group.colors, lit: group.on, tall: true, label: "Brightness") {
                model.setGroup(group.id, LightChange(on: group.on ? nil : true, brightness: $0))
            }
            if tunable {
                TonePicker(canColor: group.canColor, canTemperature: group.canTemperature, kelvinMin: group.kelvinMin, kelvinMax: group.kelvinMax,
                           hex: lead?.hex, kelvin: lead?.kelvin) { change in
                    model.setGroup(group.id, group.on ? change : LightChange(on: true).merging(change))
                }
                .id(group.id)
            }
        }
        .cardSurface(.regular)
    }

    @ViewBuilder
    private func scenes(_ scenes: [LightScene], group: LightGroup) -> some View {
        label("Scenes")
        ReorderStack(items: scenes, layout: .grid(columns: sceneColumns), session: session, name: \.name, onMove: { model.reorder(.scenes(groupId: group.id), $0) }) { scene, handle in
            // Scenes are the one list where a hold opens a menu (his pick, 28 Dec); "Reorder" is its first item.
            // Once reordering, a tile lifts almost at once and a tap does nothing.
            let tile = Button { if !session.reordering, !session.justTouched { Task { await model.recall(scene) } } } label: {
                SceneTile(name: scene.name, hexes: scene.colors, active: scene.active, reordering: session.reordering)
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(scene.name)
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
        }
        if !session.reordering {
            Button { model.sheet = .newScene(groupID: group.id) } label: { NewSceneTile() }
                .buttonStyle(.pressable)
                .disabled(group.lightIds.isEmpty)
        } else if !scenes.isEmpty {
            Text("Drag a scene to move it.").textRole(.footnote).foregroundStyle(ThemeColor.dim)
        }
    }

    @ViewBuilder
    private func lights(_ lights: [Light], group: LightGroup) -> some View {
        if !lights.isEmpty {
            label("Lights")
            ReorderStack(items: lights, layout: .cards, session: session, name: \.name, onMove: { model.reorder(.lights(groupId: group.id), $0) }) { light, handle in
                LightCard(light: light, handle: handle, reordering: session.reordering)
            }
        }
    }

    private func label(_ title: String) -> some View {
        ListHeader(title: title) {
            if session.reordering { ReorderingMark() }
        }
    }
}

/// A scene: a big orb over its name, its colour glowing in the corner; the one that is on says so and has the accent
/// around it.
struct SceneTile: View {
    var name: String
    var hexes: [String]
    var active: Bool
    var reordering = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .center) {
                Orb(hexes: hexes, size: .scene)
                Spacer(minLength: Space.xs)
                if reordering {
                    Image(systemName: "line.3.horizontal").textRole(.headline).foregroundStyle(ThemeColor.dim).accessibilityHidden(true)
                } else if active {
                    Chip("On now", tone: .accent, filled: true)
                }
            }
            Text(name).textRole(.callout, weight: .medium).multilineTextAlignment(.leading).foregroundStyle(ThemeColor.text)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .topTrailing) { glow }
        .background(active ? AnyShapeStyle(ThemeColor.field) : AnyShapeStyle(.clear))
        .cardSurface(.rows)
        .overlay {
            if active { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(ThemeColor.accent, lineWidth: 1) }
        }
        .contentShape(Rectangle())
    }

    /// The scene's colour, soft in the top corner. A gradient, not a blur, which the Mac's drawing doesn't always do.
    @ViewBuilder
    private var glow: some View {
        if let color = Glow.colors(hexes).first {
            let reach = Target.minimum + Space.l
            Circle().fill(RadialGradient(colors: [color, color.opacity(0)], center: .center, startRadius: 0, endRadius: reach))
                .frame(width: reach * 2, height: reach * 2)
                .opacity(0.3)
                .offset(x: Space.xl, y: -Space.xl)
                .accessibilityHidden(true)
        }
    }
}

/// The full-width tile under the scenes that makes another.
struct NewSceneTile: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        VStack(spacing: Space.s) {
            Image(systemName: "plus").textRole(.headline).foregroundStyle(ThemeColor.accent)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .frame(width: Space.xxl, height: Space.xxl)
                .background(ThemeColor.raised, in: Circle())
                .accessibilityHidden(true)
            Text("New scene").textRole(.callout, weight: .medium).foregroundStyle(ThemeColor.text)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.l)
        .background(ThemeColor.field, in: shape)
        .overlay { shape.strokeBorder(ThemeColor.line, style: StrokeStyle(lineWidth: 1, dash: [Space.xs, Space.xs])) }
        .contentShape(Rectangle())
    }
}

/// A light on its own card: an orb, a switch and, when it is on, a slim dimmer. Its name opens white and colour.
struct LightCard: View {
    @Environment(AppModel.self) private var model
    var light: Light
    /// In a room's list, where it can be reordered; nil on the light's own sheet.
    var handle: ReorderHandle?
    var reordering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AdaptiveRow(spacing: Space.m) { stacked in
                Button { if !reordering { model.sheet = .light(light.id) } } label: {
                    AdaptiveRow(spacing: Space.m) { _ in
                        Orb(hexes: [light.hex], lit: lit, size: .light)
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(light.name).textRole(.callout, weight: .medium).foregroundStyle(light.on ? ThemeColor.text : ThemeColor.dim)
                            if !light.reachable { Text("Not reachable").textRole(.caption).foregroundStyle(ThemeColor.warning) }
                        }
                        .multilineTextAlignment(.leading)
                        if !stacked { Spacer(minLength: 0) }
                    }
                    .frame(maxWidth: stacked ? .infinity : nil, minHeight: Target.minimum, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityHint(reordering ? "" : "Opens white and colour")
                if reordering, let handle {
                    ReorderGrip(handle: handle)
                } else {
                    HStack(spacing: Space.m) {
                        if light.canDim || !light.on {
                            Text(light.on ? "\(light.brightness)%" : "Off").textRole(.figureFootnote).foregroundStyle(ThemeColor.dim)
                        }
                        if stacked { Spacer(minLength: 0) }
                        Switch(light.name, isOn: Binding(get: { light.on }, set: { model.setLight(light.id, LightChange(on: $0)) }))
                    }
                }
            }
            .reorderHold(handle)
            if dimmer {
                GlowSlider(value: light.brightness, hexes: [light.hex], lit: true, label: "\(light.name) brightness") {
                    model.setLight(light.id, LightChange(brightness: $0))
                }
                .padding(.top, -Space.xs)
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.top, Space.xs)
        .padding(.bottom, dimmer ? 0 : Space.xs)
        .background { if !light.on { Rectangle().fill(ThemeColor.background).opacity(0.5) } }
        .cardSurface(.rows)
        .disabled(!light.reachable && !reordering)
    }

    private var lit: Bool { light.on && light.reachable }
    private var dimmer: Bool { light.canDim && light.on && !reordering }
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
                    LightCard(light: light)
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
