import Foundation
import LightsKit
import Observation
import SharedLog

/// What a change is sent to.
enum Receiver: Hashable, Sendable {
    case group(String)
    case light(String)

    var id: String {
        switch self {
        case let .group(id), let .light(id): id
        }
    }
}

/// A sheet over the tabs.
enum Sheet: Identifiable {
    case settings
    case light(String)
    case newScene(groupID: String)
    case editScene(LightScene)
    case automation(AutomationDraft, id: String?)

    var id: String {
        switch self {
        case .settings: "settings"
        case let .light(id): "light-\(id)"
        case let .newScene(groupID): "new-scene-\(groupID)"
        case let .editScene(scene): "scene-\(scene.id)"
        case let .automation(draft, id): "automation-\(id ?? "new-\(draft.kind.rawValue)")"
        }
    }
}

enum Link: Equatable {
    case connecting
    case live
    case failed(String)
}

/// What every screen shares: the connection, the home as the server last sent it, and the changes on their way.
@MainActor @Observable
final class AppModel {
    static let defaultServer = "http://127.0.0.1:8801"
    /// How long a room or light being dragged ignores what the server says about it.
    static let holdSeconds: TimeInterval = 1.5

    var home: Home?
    var link = Link.connecting
    /// The last change the server refused, in words.
    var actionError: String?
    var path: [String] = []
    var tab = "home"
    var sheet: Sheet?
    var serverURL: String
    var token: String
    /// Changes when the connection should start over: a new address, or the app coming back to the front.
    var connectionID = 0

    @ObservationIgnored private var holds: [String: Date] = [:]
    /// Orders he has set that the server hasn't confirmed yet: a state that left before them must not undo them.
    @ObservationIgnored private var ordersOnTheirWay: [OrderList: [String]] = [:]
    @ObservationIgnored private lazy var sender = LatestSender<Receiver, LightChange>(merge: { $0.merging($1) }, send: { [weak self] target, change in
        await self?.send(target, change)
    })

    init() {
        let defaults = UserDefaults.standard
        serverURL = defaults.string(forKey: "serverURL") ?? Self.defaultServer
        // The token lives in the Keychain. A launch argument (-token) is for the local sample server, and a hidden
        // test copy never opens the Keychain or takes the connection file: both belong to the installed app.
        token = defaults.string(forKey: "token") ?? (Self.isTestCopy ? "" : Keychain.read("token") ?? "")
        if !Self.isTestCopy { adoptConnectionFile() }
    }

    static var isTestCopy: Bool {
        #if os(macOS) && DEBUG
        return TestCopy.active
        #else
        return false
        #endif
    }

    /// A one-time `connection.json` ({"url", "token"}) left by `ops/provision-device.sh`: saved to the Keychain and
    /// settings, then deleted, so nobody types a token on the device. iPhone: the app's Documents folder; Mac:
    /// ~/Library/Application Support/Lights.
    private func adoptConnectionFile() {
        #if os(iOS)
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        #else
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Lights")
        #endif
        guard let file = folder?.appendingPathComponent("connection.json"),
              let data = try? Data(contentsOf: file),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let url = body["url"], let token = body["token"], !url.isEmpty, !token.isEmpty
        else { return }
        saveConnection(url: url, token: token)
        do { try FileManager.default.removeItem(at: file) } catch { AppLog.store.failed("remove connection file", error) }
    }

    var api: LightsAPI? {
        guard let url = URL(string: serverURL.trimmingCharacters(in: .whitespaces)), url.scheme != nil else { return nil }
        return LightsAPI(base: url, token: token)
    }

    func saveConnection(url: String, token: String) {
        serverURL = url
        self.token = token
        UserDefaults.standard.set(url, forKey: "serverURL")
        Keychain.write("token", token)
        connectionID += 1
    }

    // MARK: Live state

    /// Follows the server until cancelled: the whole home first, then each change. A dropped connection is tried
    /// again after 1 s, then 2, 4, 8 and every 15.
    func follow() async {
        var delay = 1.0
        while !Task.isCancelled {
            guard let api else {
                link = .failed("Set the server address first.")
                return
            }
            do {
                for try await event in api.events() {
                    delay = 1
                    link = .live
                    take(event)
                }
            } catch {
                if Task.isCancelled { return }
                link = .failed(error.localizedDescription)
                AppLog.network.failed("event stream", error)
            }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            delay = min(delay * 2, 15)
        }
    }

    private func take(_ event: ServerEvent) {
        switch event {
        case let .state(state):
            home?.apply(state, holding: holding)
            keepOrders()
        case let .home(new):
            guard var shown = home else {
                home = new
                return
            }
            shown.scenes = new.scenes
            shown.automations = new.automations
            shown.sunset = new.sunset
            shown.apply(new.state, holding: holding)
            home = shown
            keepOrders()
        }
    }

    private func keepOrders() {
        for (list, ids) in ordersOnTheirWay { home?.reorder(list, ids) }
    }

    private var holding: Set<String> {
        let now = Date()
        holds = holds.filter { $0.value > now }
        return Set(holds.keys)
    }

    // MARK: Changes

    /// Changes a room or zone: shown at once, sent newest-first.
    func setGroup(_ id: String, _ change: LightChange) {
        guard var home, let index = home.groups.firstIndex(where: { $0.id == id }) else { return }
        var group = home.groups[index]
        if let on = change.on {
            group.on = on
            group.lightsOn = on ? max(group.lightsOn, group.lightIds.count) : 0
        }
        if let brightness = change.brightness { group.brightness = brightness }
        let shown = change.color ?? change.kelvin.map(LightColor.hex(kelvin:))
        if let shown { group.colors = [shown] }
        home.groups[index] = group
        for light in home.lights.indices where group.lightIds.contains(home.lights[light].id) {
            if let on = change.on { home.lights[light].on = on }
            if let shown, home.lights[light].on { home.lights[light].hex = shown }
        }
        self.home = home
        submit(.group(id), change)
    }

    func setLight(_ id: String, _ change: LightChange) {
        guard let index = home?.lights.firstIndex(where: { $0.id == id }) else { return }
        if let on = change.on { home?.lights[index].on = on }
        if let brightness = change.brightness { home?.lights[index].brightness = brightness }
        if let color = change.color {
            home?.lights[index].hex = color
            home?.lights[index].kelvin = nil
        }
        if let kelvin = change.kelvin {
            home?.lights[index].kelvin = kelvin
            home?.lights[index].hex = LightColor.hex(kelvin: kelvin)
        }
        submit(.light(id), change)
    }

    private func submit(_ target: Receiver, _ change: LightChange) {
        holds[target.id] = Date().addingTimeInterval(Self.holdSeconds)
        sender.submit(target, change)
    }

    private func send(_ target: Receiver, _ change: LightChange) async {
        guard let api else { return }
        do {
            switch target {
            case let .group(id): try await api.setGroup(id, change)
            case let .light(id): try await api.setLight(id, change)
            }
            actionError = nil
        } catch {
            // What the screen shows is now a guess: say so and take the server's word again.
            holds[target.id] = nil
            failed("set light state", error)
            await reload()
        }
    }

    /// Runs one write. Returns whether it worked; a failure is shown and logged.
    @discardableResult
    func perform(_ what: StaticString, _ work: (LightsAPI) async throws -> Void) async -> Bool {
        guard let api else {
            actionError = "Set the server address first."
            return false
        }
        do {
            try await work(api)
            actionError = nil
            return true
        } catch {
            failed(what, error)
            return false
        }
    }

    private func failed(_ what: StaticString, _ error: any Error) {
        actionError = error.localizedDescription
        AppLog.network.failed(what, error)
    }

    func reload() async {
        guard let api else { return }
        do { home = try await api.home() } catch { AppLog.network.failed("reload home", error) }
    }

    func recall(_ scene: LightScene) async {
        // Shown as chosen at once; the server's next state says which scenes are really on.
        if let home {
            for index in home.scenes.indices where home.scenes[index].groupId == scene.groupId {
                self.home?.scenes[index].active = home.scenes[index].id == scene.id
            }
        }
        await perform("recall scene") { try await $0.recallScene(scene.id) }
    }

    func setAutomation(_ id: String, enabled: Bool) async {
        if let index = home?.automations.firstIndex(where: { $0.id == id }) { home?.automations[index].enabled = enabled }
        if await !perform("set automation", { try await $0.setAutomation(id, enabled: enabled) }) { await reload() }
    }

    /// Puts a list in a new order: shown at once, then kept on the server for every device.
    func reorder(_ list: OrderList, _ ids: [String]) {
        guard home?.ids(of: list) != ids else { return }
        home?.reorder(list, ids)
        ordersOnTheirWay[list] = ids
        Task {
            let saved = await perform("set order") { try await $0.setOrder(list, ids) }
            if ordersOnTheirWay[list] == ids { ordersOnTheirWay[list] = nil }
            if !saved { await reload() }
        }
    }

    /// One section of the automations in a new order; the other sections keep their places.
    func reorderAutomations(_ section: [String]) {
        guard let home else { return }
        reorder(.automations, Ordering.weave(section, into: home.ids(of: .automations)))
    }

    // MARK: Launch routes

    /// Debug builds only: `-route room:<name>`, `automations`, `light:<name>`, `new-scene:<room>`,
    /// `scene:<room>/<name>`, `automation:<name>`, `new-automation:<kind>` or `settings` opens that screen once the
    /// home has loaded, so the apps can be looked at without anyone tapping.
    func openLaunchRoute() {
        #if DEBUG
        guard let home, let route = UserDefaults.standard.string(forKey: "route"), !routeTaken else { return }
        routeTaken = true
        let parts = route.split(separator: ":", maxSplits: 1).map(String.init)
        let rest = parts.count > 1 ? parts[1] : ""
        let group = home.groups.first { $0.name == rest.split(separator: "/").first.map(String.init) }
        switch parts[0] {
        case "room": if let group { path = [group.id] }
        case "automations": tab = "automations"
        case "settings": sheet = .settings
        case "light": if let light = home.lights.first(where: { $0.name == rest }) { sheet = .light(light.id) }
        case "new-scene": if let group { path = [group.id]; sheet = .newScene(groupID: group.id) }
        case "scene":
            let name = rest.split(separator: "/").last.map(String.init)
            if let group, let scene = home.scenes(in: group.id).first(where: { $0.name == name }) {
                path = [group.id]
                sheet = .editScene(scene)
            }
        case "automation":
            tab = "automations"
            if let item = home.automations.first(where: { $0.name == rest }) { sheet = .automation(AutomationDraft(editing: item), id: item.id) }
        case "new-automation":
            tab = "automations"
            if let kind = AutomationKind(rawValue: rest), let first = home.rooms.first {
                sheet = .automation(AutomationDraft(kind: kind, groupId: first.id), id: nil)
            }
        default: break
        }
        #endif
    }

    @ObservationIgnored private var routeTaken = false
}
