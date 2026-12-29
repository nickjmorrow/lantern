import LightsKit
import SharedUI
import SwiftUI

/// Everything the bridge runs by itself: timers, wake-up and wind-down, schedules.
struct AutomationsView: View {
    @Environment(AppModel.self) private var model
    @State private var session = ReorderSession()

    private static let sections: [(title: String, kinds: [AutomationKind])] = [
        ("Timers", [.timer]), ("Sleep & wake", [.wakeUp, .goToSleep]), ("Schedules", [.schedule]), ("Other", [.other]),
    ]

    var body: some View {
        HeadedScroll(scrollDisabled: session.dragging) {
            header
        } content: {
            StatusNotices()
            if let home = model.home {
                if home.automations.isEmpty {
                    EmptyState("Nothing runs by itself yet", systemImage: "clock", message: "Add a schedule, a wake-up, a wind-down or a timer.")
                }
                ForEach(Self.sections, id: \.title) { section in
                    let items = home.automations.filter { section.kinds.contains($0.kind) }
                    if !items.isEmpty {
                        ListHeader(title: section.title) {
                            if session.reordering { ReorderingMark() }
                        }
                        ReorderStack(items: items, layout: .cards, session: session, name: \.name, onMove: { model.reorderAutomations($0) }) { item, handle in
                            AutomationRow(item: item, handle: handle, reordering: session.reordering)
                        }
                    }
                }
            } else if model.link == .connecting {
                ProgressView().frame(maxWidth: .infinity).padding(.top, Space.xxl)
            }
        }
        .animate(Motion.standard, value: session.reordering)
        .navigationTitle("Automations")
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
        #endif
            .onDisappear { session.reordering = false }
    }

    private var header: some View {
        ScreenHeader(title: "Automations") {
            if session.reordering {
                ReorderDoneButton(session: session)
            } else {
                add
            }
        }
    }

    private var add: some View {
        Menu {
            ForEach(AutomationKind.creatable, id: \.self) { kind in
                Button(kind.label, systemImage: kind.symbol) {
                    guard let first = model.home?.rooms.first ?? model.home?.groups.first else { return }
                    model.sheet = .automation(AutomationDraft(kind: kind, groupId: first.id), id: nil)
                }
            }
        } label: {
            RoundMark(symbol: "plus")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.home?.groups.isEmpty != false)
        .accessibilityLabel("Add")
    }
}

/// One automation on its own card: an orb in the colour of what it does, its name, one line about it and a switch.
struct AutomationRow: View {
    @Environment(AppModel.self) private var model
    var item: Automation
    var handle: ReorderHandle
    var reordering = false

    var body: some View {
        AdaptiveRow(spacing: Space.m) { stacked in
            Button(action: edit) {
                AdaptiveRow(spacing: Space.m) { _ in
                    Orb(hexes: hexes, lit: item.enabled && !hexes.isEmpty, size: .light)
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(item.name).textRole(.callout, weight: .medium).foregroundStyle(item.enabled ? ThemeColor.text : ThemeColor.dim)
                        Text(detail).textRole(.footnote).foregroundStyle(ThemeColor.dim)
                    }
                    .multilineTextAlignment(.leading)
                    if !stacked { Spacer(minLength: 0) }
                }
                .frame(maxWidth: stacked ? .infinity : nil, minHeight: Target.minimum, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .disabled(!item.editable)
            .accessibilityHint(item.editable && !reordering ? "Opens it for editing" : "")
            if reordering {
                ReorderGrip(handle: handle)
            } else {
                Switch(item.name, isOn: Binding(get: { item.enabled }, set: { on in Task { await model.setAutomation(item.id, enabled: on) } }))
            }
        }
        .reorderHold(handle)
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
        .background { if !item.enabled { Rectangle().fill(ThemeColor.background).opacity(0.5) } }
        .cardSurface(.rows)
    }

    /// The orb's colour, by kind: a timer amber, a wake-up gold, a wind-down orange, and a schedule the colours of
    /// the scene it switches on (dull when it only switches off).
    private var hexes: [String] {
        switch item.kind {
        case .timer: [LightColor.hex(kelvin: 2600)]
        case .wakeUp: [LightColor.hex(kelvin: 3200)]
        case .goToSleep: [LightColor.hex(kelvin: 2000)]
        case .schedule: model.home?.scenes.first { $0.id == item.sceneId }?.colors ?? []
        case .other: []
        }
    }

    /// "Living room to Read · 07:00 · Weekdays". One the app can't read as a whole keeps the bridge's own words.
    private var detail: String {
        guard item.kind != .other, let group = model.home?.group(item.groupId) else { return item.summary }
        var target = group.name
        if item.kind == .schedule || item.kind == .timer {
            if let scene = model.home?.scenes.first(where: { $0.id == item.sceneId }) {
                target += " to \(scene.name)"
            } else if item.turnsOff {
                target += " off"
            }
        }
        // A timer's length isn't in the bridge's own description of it, and what is left of it isn't known.
        if item.kind == .timer { return [target, item.minutes.map { "\($0) min" }].compactMap(\.self).joined(separator: Self.between) }
        let when = item.at.map { $0.type == "time" ? String(format: "%02d:%02d", $0.hour, $0.minute) : $0.type.capitalized }
        return [target, when, days].compactMap(\.self).joined(separator: Self.between)
    }

    /// The dot stays with the part before it when the line wraps.
    private static let between = "\u{00A0}· "

    private var days: String {
        let all = AutomationDraft.allDays
        let chosen = all.filter(item.days.contains)
        if chosen.isEmpty { return "Once" }
        if chosen == all { return "Every day" }
        if chosen == Array(all.prefix(5)) { return "Weekdays" }
        if chosen == Array(all.suffix(2)) { return "Weekends" }
        return chosen.map { $0.prefix(3).capitalized }.joined(separator: ", ")
    }

    private func edit() { if reordering { return }; model.sheet = .automation(AutomationDraft(editing: item), id: item.id) }
}

/// Makes or changes a schedule, wake-up, wind-down or timer. Only what its kind uses is shown.
struct AutomationEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AutomationDraft
    private let original: AutomationDraft
    var id: String?
    @State private var saving = false
    @State private var confirmingDelete = false

    init(draft: AutomationDraft, id: String?) {
        _draft = State(initialValue: draft)
        original = draft
        self.id = id
    }

    private static let shortDays = ["monday": "Mon", "tuesday": "Tue", "wednesday": "Wed", "thursday": "Thu", "friday": "Fri", "saturday": "Sat", "sunday": "Sun"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                StatusNotices()
                TextField("\(draft.kind.label) name", text: $draft.name)
                    .fieldSurface(error: draft.name.isEmpty ? nil : draft.problem.flatMap { $0.hasPrefix("Names") ? $0 : nil })
                RowGroup {
                    if id == nil {
                        PickerRow("Where", selection: $draft.groupId, options: model.home?.groups.map(\.id) ?? []) { model.home?.group($0)?.name ?? "" }
                    } else {
                        ListRow("Where", value: model.home?.group(draft.groupId)?.name)
                    }
                    if draft.kind == .timer {
                        StepperRow("Runs for", value: $draft.minutes, in: 1...1440, step: draft.minutes < 10 ? 1 : 5) { "\($0) min" }
                    } else {
                        if draft.kind == .schedule {
                            PickerRow("Starts at", selection: $draft.at.type, options: ["time", "sunrise", "sunset"]) { $0 == "time" ? "A time" : $0.capitalized }
                        }
                        if draft.at.type == "time" {
                            DateRow(draft.kind == .wakeUp ? "Fully bright at" : "Time", date: clock, components: .hourAndMinute)
                        }
                    }
                }
                if draft.kind != .timer {
                    SectionLabel("Days").padding(.top, Space.s)
                    FlowLayout {
                        ForEach(AutomationDraft.allDays, id: \.self) { day in
                            FilterChip(Self.shortDays[day] ?? day, isOn: draft.days.contains(day)) {
                                if draft.days.contains(day) { draft.days.removeAll { $0 == day } } else { draft.days.append(day) }
                            }
                        }
                    }
                    if draft.days.isEmpty, draft.mayHaveNoDays {
                        Text("No days: it runs once, the next time that hour comes.").textRole(.footnote).foregroundStyle(ThemeColor.dim)
                    }
                }
                SectionLabel("What it does").padding(.top, Space.s)
                RowGroup {
                    switch draft.kind {
                    case .schedule, .timer:
                        PickerRow(draft.kind == .timer ? "When it ends" : "Switch on", selection: $draft.sceneId, options: sceneChoices) { choice in
                            choice.flatMap { id in model.home?.scenes.first { $0.id == id }?.name } ?? "Turn the lights off"
                        }
                        if draft.kind == .schedule {
                            StepperRow("Fade", value: $draft.fadeMinutes, in: 0...60, step: 5) { $0 == 0 ? "None" : "\($0) min" }
                        }
                    case .wakeUp:
                        StepperRow("Brightens over", value: $draft.fadeMinutes, in: 5...60, step: 5) { "\($0) min" }
                        StepperRow("Up to", value: $draft.endBrightness, in: 10...100, step: 10) { "\($0)%" }
                    case .goToSleep:
                        StepperRow("Dims over", value: $draft.fadeMinutes, in: 5...60, step: 5) { "\($0) min" }
                    case .other:
                        ListRow("Made in another app", subtitle: "It can be switched on and off here.")
                    }
                }
                if let problem = draft.problem, !draft.name.isEmpty, !problem.hasPrefix("Names") {
                    Text(problem).textRole(.footnote).foregroundStyle(ThemeColor.warning)
                }
                if id != nil {
                    Button("Delete \(draft.kind.label.lowercased())", role: .destructive) { confirmingDelete = true }
                        .buttonStyle(.secondary)
                        .padding(.top, Space.s)
                }
            }
            .padding(Space.l)
        }
        .navigationTitle(id == nil ? "New \(draft.kind.label.lowercased())" : draft.kind.label)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .sheetActions(doneTitle: "Save", doneDisabled: draft.problem != nil || saving, onCancel: { dismiss() }, onDone: save)
            .onChange(of: draft.groupId) { draft.sceneId = nil }
            .confirmationDialog("Delete \(draft.name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    guard let id else { return }
                    Task { if await model.perform("delete automation", { try await $0.deleteAutomation(id) }) { dismiss() } }
                }
            }
    }

    /// "Turn the lights off" (nil), then the room's scenes.
    private var sceneChoices: [String?] { [nil] + (model.home?.scenes(in: draft.groupId).map(\.id) ?? []) }

    private var clock: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: draft.at.hour, minute: draft.at.minute, second: 0, of: Date()) ?? Date()
        } set: { new in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: new)
            draft.at.hour = parts.hour ?? draft.at.hour
            draft.at.minute = parts.minute ?? draft.at.minute
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            let draft = draft
            let done: Bool = if let id {
                await model.perform("update automation") { try await $0.updateAutomation(id, draft, from: original) }
            } else {
                await model.perform("create automation") { _ = try await $0.createAutomation(draft) }
            }
            if done { dismiss() }
        }
    }
}
