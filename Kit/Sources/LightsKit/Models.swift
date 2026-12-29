import Foundation

/// A room or a zone: lights that are switched and dimmed together.
public struct LightGroup: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var kind: String
    public var archetype: String
    public var on: Bool
    public var brightness: Int
    public var lightIds: [String]
    public var lightsOn: Int
    /// What its lit lights are showing now, as hex, at most five.
    public var colors: [String]
    public var canColor: Bool
    public var canTemperature: Bool
    public var kelvinMin: Int?
    public var kelvinMax: Int?

    public var isZone: Bool { kind == "zone" }

    /// "3 of 4 lights on", "Off", "No lights".
    public var status: String {
        if lightIds.isEmpty { return "No lights" }
        if !on || lightsOn == 0 { return "Off" }
        return "\(lightsOn) of \(lightIds.count) light\(lightIds.count == 1 ? "" : "s") on"
    }
}

public struct Light: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var roomId: String?
    public var on: Bool
    public var brightness: Int
    public var hex: String
    public var kelvin: Int?
    public var canDim: Bool
    public var canColor: Bool
    public var canTemperature: Bool
    public var kelvinMin: Int?
    public var kelvinMax: Int?
    public var reachable: Bool
}

public struct Scene: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var groupId: String
    public var active: Bool
    public var colors: [String]
}

/// One light's setting inside a scene.
public struct SceneLight: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var on: Bool
    public var brightness: Int?
    public var hex: String?
    public var kelvin: Int?

    public init(id: String, on: Bool, brightness: Int? = nil, hex: String? = nil, kelvin: Int? = nil) {
        self.id = id
        self.on = on
        self.brightness = brightness
        self.hex = hex
        self.kelvin = kelvin
    }

    /// As the server takes it: a white temperature wins over the colour it is drawn in.
    var setting: Setting { Setting(id: id, on: on, brightness: on ? brightness : nil, color: on && kelvin == nil ? hex : nil, kelvin: on ? kelvin : nil) }

    struct Setting: Encodable { var id: String; var on: Bool; var brightness: Int?; var color: String?; var kelvin: Int? }
}

public struct SceneDetail: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var groupId: String
    public var lights: [SceneLight]
}

/// When an automation runs: a clock time, or sunrise or sunset.
public struct TimePoint: Codable, Hashable, Sendable {
    public var type: String
    public var hour: Int
    public var minute: Int

    public init(type: String = "time", hour: Int = 7, minute: Int = 0) {
        self.type = type
        self.hour = hour
        self.minute = minute
    }
}

public enum AutomationKind: String, Codable, CaseIterable, Sendable {
    case schedule, wakeUp = "wake_up", goToSleep = "go_to_sleep", timer, other

    public var label: String {
        switch self {
        case .schedule: "Schedule"
        case .wakeUp: "Wake-up"
        case .goToSleep: "Wind-down"
        case .timer: "Timer"
        case .other: "Other"
        }
    }

    public var symbol: String {
        switch self {
        case .schedule: "clock"
        case .wakeUp: "sunrise"
        case .goToSleep: "moon"
        case .timer: "timer"
        case .other: "gearshape"
        }
    }

    /// The kinds this app can make.
    public static let creatable: [AutomationKind] = [.schedule, .wakeUp, .goToSleep, .timer]
}

public struct Automation: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var kind: AutomationKind
    public var kindName: String
    public var enabled: Bool
    public var groupId: String?
    public var at: TimePoint?
    public var days: [String]
    public var fadeMinutes: Int?
    public var sceneId: String?
    public var turnsOff: Bool
    public var endBrightness: Int?
    public var minutes: Int?
    public var summary: String
    public var editable: Bool
}

/// What the server sends as lights change: every group and light, and which scenes are on.
public struct HomeState: Codable, Equatable, Sendable {
    public var revision: Int
    public var bridgeOnline: Bool
    public var groups: [LightGroup]
    public var lights: [Light]
    public var activeSceneIds: [String]
}

/// Everything: the state plus the scenes and automations.
public struct Home: Codable, Equatable, Sendable {
    public var revision: Int
    public var bridgeOnline: Bool
    public var groups: [LightGroup]
    public var lights: [Light]
    public var activeSceneIds: [String]
    public var scenes: [Scene]
    public var automations: [Automation]
    public var sunset: String?

    public var rooms: [LightGroup] { groups.filter { !$0.isZone } }
    public var zones: [LightGroup] { groups.filter(\.isZone) }

    public func group(_ id: String?) -> LightGroup? { groups.first { $0.id == id } }
    public func light(_ id: String) -> Light? { lights.first { $0.id == id } }
    public func lights(in group: LightGroup) -> [Light] { group.lightIds.compactMap(light) }
    public func scenes(in groupId: String) -> [Scene] { scenes.filter { $0.groupId == groupId } }

    /// Takes a newer state from the server. Groups and lights in `holding` keep the on and brightness shown now:
    /// they are being dragged, and an echo of an earlier point in the drag must not pull the slider back.
    public mutating func apply(_ state: HomeState, holding: Set<String> = []) {
        let shownGroups = Dictionary(groups.map { ($0.id, $0) }) { first, _ in first }
        let shownLights = Dictionary(lights.map { ($0.id, $0) }) { first, _ in first }
        revision = state.revision
        bridgeOnline = state.bridgeOnline
        groups = state.groups.map { new in
            guard holding.contains(new.id), let shown = shownGroups[new.id] else { return new }
            var kept = new
            kept.on = shown.on
            kept.brightness = shown.brightness
            return kept
        }
        lights = state.lights.map { new in
            guard holding.contains(new.id), let shown = shownLights[new.id] else { return new }
            var kept = new
            kept.on = shown.on
            kept.brightness = shown.brightness
            return kept
        }
        activeSceneIds = state.activeSceneIds
        for index in scenes.indices { scenes[index].active = state.activeSceneIds.contains(scenes[index].id) }
    }

    public var state: HomeState {
        HomeState(revision: revision, bridgeOnline: bridgeOnline, groups: groups, lights: lights, activeSceneIds: activeSceneIds)
    }
}

/// A change to a room, zone or light. Fields left nil stay as they are.
public struct LightChange: Encodable, Equatable, Sendable {
    public var on: Bool?
    public var brightness: Int?
    public var color: String?
    public var kelvin: Int?

    public init(on: Bool? = nil, brightness: Int? = nil, color: String? = nil, kelvin: Int? = nil) {
        self.on = on
        self.brightness = brightness
        self.color = color
        self.kelvin = kelvin
    }

    /// This change with a later one on top. A colour replaces a white temperature and the other way round, since the
    /// server takes one or the other.
    public func merging(_ later: LightChange) -> LightChange {
        var out = self
        if let on = later.on { out.on = on }
        if let brightness = later.brightness { out.brightness = brightness }
        if let color = later.color { out.color = color; out.kelvin = nil }
        if let kelvin = later.kelvin { out.kelvin = kelvin; out.color = nil }
        return out
    }
}

/// An automation being made or edited. Only the fields its kind uses are sent.
public struct AutomationDraft: Equatable, Sendable {
    public var kind: AutomationKind
    public var name: String
    public var groupId: String
    public var at: TimePoint
    public var days: [String]
    /// 0 means no fade (a schedule only; wake-up and wind-down always fade).
    public var fadeMinutes: Int
    /// nil turns the room off.
    public var sceneId: String?
    public var endBrightness: Int
    public var minutes: Int
    /// An automation made elsewhere to run once has no days; it may stay that way.
    public var mayHaveNoDays = false

    public static let allDays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]

    public init(kind: AutomationKind, groupId: String) {
        self.kind = kind
        name = ""
        self.groupId = groupId
        at = TimePoint(hour: kind == .goToSleep ? 22 : 7, minute: kind == .goToSleep ? 30 : 0)
        days = Self.allDays
        fadeMinutes = kind == .schedule ? 0 : 30
        sceneId = nil
        endBrightness = 100
        minutes = 15
    }

    public init(editing automation: Automation) {
        self.init(kind: automation.kind, groupId: automation.groupId ?? "")
        name = automation.name
        at = automation.at ?? at
        days = Self.allDays.filter(automation.days.contains)
        mayHaveNoDays = automation.days.isEmpty
        fadeMinutes = automation.fadeMinutes ?? (kind == .schedule ? 0 : 30)
        sceneId = automation.sceneId
        endBrightness = automation.endBrightness ?? 100
        minutes = automation.minutes ?? 15
    }

    /// What stops Save, in words, or nil when it can be saved.
    public var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give it a name." }
        if name.trimmingCharacters(in: .whitespaces).count > 32 { return "Names are at most 32 characters." }
        if groupId.isEmpty { return "Pick a room or zone." }
        if kind != .timer, days.isEmpty, !mayHaveNoDays { return "Pick at least one day." }
        return nil
    }

    /// The fields that differ from `original`, as the server takes them. An edit sends only these, so whatever
    /// else the bridge holds for the automation (a sunset offset, a fade longer than this app offers, no days at
    /// all) is left exactly as it was. Empty when nothing changed.
    func changes(from original: AutomationDraft) -> [String: JSONValue] {
        let before = original.body(creating: false)
        return body(creating: false).filter { before[$0.key] != $0.value }
    }

    /// The JSON the server takes. `creating` adds the kind and the room, which can't change afterwards.
    func body(creating: Bool) -> [String: JSONValue] {
        var out: [String: JSONValue] = ["name": .string(name.trimmingCharacters(in: .whitespaces))]
        if creating {
            out["kind"] = .string(kind.rawValue)
            out["groupId"] = .string(groupId)
        }
        let scene: JSONValue = sceneId.map(JSONValue.string) ?? .null
        let fade: JSONValue = fadeMinutes > 0 ? .int(fadeMinutes) : .null
        if kind != .timer {
            out["at"] = .object(["type": .string(at.type), "hour": .int(at.hour), "minute": .int(at.minute)])
            out["days"] = .array(Self.allDays.filter(days.contains).map(JSONValue.string))
        }
        switch kind {
        case .schedule:
            out["sceneId"] = scene
            out["fadeMinutes"] = fade
        case .wakeUp:
            out["fadeMinutes"] = .int(max(1, fadeMinutes))
            out["endBrightness"] = .int(endBrightness)
        case .goToSleep:
            out["fadeMinutes"] = .int(max(1, fadeMinutes))
        case .timer:
            out["minutes"] = .int(minutes)
            out["sceneId"] = scene
        case .other:
            break
        }
        return out
    }
}

/// JSON with an explicit null, which the server reads as "off" for a scene and "none" for a fade.
enum JSONValue: Encodable, Equatable {
    case string(String), int(Int), bool(Bool), null
    case array([JSONValue])
    case object([String: JSONValue])

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .int(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case .null: try container.encodeNil()
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }
}
