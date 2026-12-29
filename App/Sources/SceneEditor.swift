import LightsKit
import SharedUI
import SwiftUI

/// Makes a scene or changes one: a name, and what each light in the room does when it is switched on.
/// A new scene starts from how the room looks now.
struct SceneEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var groupID: String
    var scene: LightScene?

    @State private var name = ""
    @State private var lights: [SceneLight] = []
    /// The scene's lights as it was opened: saving sends only the ones changed since.
    @State private var opening: [SceneLight] = []
    @State private var loaded = false
    @State private var loadError: String?
    @State private var opened: String?
    @State private var saving = false
    @State private var confirmingDelete = false

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var problem: String? {
        if trimmed.isEmpty { return nil }
        return trimmed.count > 32 ? "Names are at most 32 characters." : nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                StatusNotices()
                TextField("Scene name", text: $name).fieldSurface(error: problem)
                if let loadError {
                    Notice("Couldn't open the scene", message: loadError, tone: .danger)
                } else if !loaded {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, Space.xl)
                } else {
                    SectionLabel("Lights", count: lights.count).padding(.top, Space.s)
                    RowGroup {
                        ForEach($lights) { $light in
                            if let known = model.home?.light(light.id) { row($light, known) }
                        }
                    }
                    if let scene {
                        Button("Save how the room looks now", systemImage: "camera") {
                            Task { if await model.perform("update scene", { try await $0.updateScene(scene.id, saveCurrent: true) }) { dismiss() } }
                        }
                        .buttonStyle(.secondary)
                        .padding(.top, Space.s)
                        Button("Delete scene", role: .destructive) { confirmingDelete = true }
                            .buttonStyle(.secondary)
                    }
                }
            }
            .padding(Space.l)
        }
        .navigationTitle(scene == nil ? "New scene" : "Edit scene")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .sheetActions(doneTitle: "Save", doneDisabled: trimmed.isEmpty || problem != nil || !loaded || saving, onCancel: { dismiss() }, onDone: save)
            .task { await load() }
            .confirmationDialog("Delete \(scene?.name ?? "this scene")?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete scene", role: .destructive) {
                    guard let scene else { return }
                    Task { if await model.perform("delete scene", { try await $0.deleteScene(scene.id) }) { dismiss() } }
                }
            }
    }

    private func row(_ light: Binding<SceneLight>, _ known: Light) -> some View {
        let shown = light.wrappedValue
        return ListRowFrame {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.m) {
                    Button { opened = opened == shown.id ? nil : shown.id } label: {
                        HStack(spacing: Space.m) {
                            Swatch(hexes: [shown.hex ?? known.hex], lit: shown.on, round: true)
                            Text(known.name).textRole(.body).foregroundStyle(ThemeColor.text)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .disabled(!shown.on || !(known.canColor || known.canTemperature))
                    .accessibilityHint("Shows white and colour")
                    Switch(known.name, isOn: light.on)
                }
                if shown.on, known.canDim {
                    HStack(spacing: Space.m) {
                        GlowSlider(value: shown.brightness ?? 100, hexes: [shown.hex ?? known.hex], lit: true, label: "\(known.name) brightness") {
                            light.wrappedValue.brightness = $0
                        }
                        Text("\(shown.brightness ?? 100)%").textRole(.figureSmall).foregroundStyle(ThemeColor.dim)
                            .frame(minWidth: Target.minimum, alignment: .trailing)
                    }
                }
                if shown.on, opened == shown.id {
                    TonePicker(canColor: known.canColor, canTemperature: known.canTemperature, kelvinMin: known.kelvinMin, kelvinMax: known.kelvinMax,
                               hex: shown.hex, kelvin: shown.kelvin) { change in
                        if let kelvin = change.kelvin {
                            light.wrappedValue.kelvin = kelvin
                            light.wrappedValue.hex = LightColor.hex(kelvin: kelvin)
                        } else if let color = change.color {
                            light.wrappedValue.kelvin = nil
                            light.wrappedValue.hex = color
                        }
                    }
                    .padding(.top, Space.xs)
                }
            }
        }
        .animate(value: opened)
    }

    private func load() async {
        guard !loaded else { return }
        guard let scene else {
            guard let home = model.home, let group = home.group(groupID) else { return }
            lights = home.lights(in: group).map { light in
                SceneLight(id: light.id, on: light.on, brightness: light.canDim ? light.brightness : nil,
                           hex: light.canColor || light.canTemperature ? light.hex : nil, kelvin: light.canTemperature ? light.kelvin : nil)
            }
            loaded = true
            return
        }
        name = scene.name
        guard let api = model.api else { return }
        do {
            lights = try await api.scene(scene.id).lights
            opening = lights
            loaded = true
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            let done: Bool = if let scene {
                await model.perform("update scene") {
                    try await $0.updateScene(scene.id, name: trimmed == scene.name ? nil : trimmed, lights: lights.filter { !opening.contains($0) })
                }
            } else {
                await model.perform("create scene") { _ = try await $0.createScene(name: trimmed, groupId: groupID, lights: lights) }
            }
            if done { dismiss() }
        }
    }
}
