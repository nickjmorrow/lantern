import Foundation

public struct APIError: Error, LocalizedError, Equatable, Sendable {
    public var status: Int
    public var message: String
    public var errorDescription: String? { message }
    public init(status: Int, message: String) {
        self.status = status
        self.message = message
    }
}

/// What the server streams while the app is open.
public enum ServerEvent: Equatable, Sendable {
    case home(Home)
    case state(HomeState)
}

/// Reads the server's event stream a line at a time. Each event is an `event:` line then one `data:` line; blank
/// lines and `:` comments carry nothing (URLSession's line reader drops blank lines anyway).
public struct EventParser: Sendable {
    private var name = ""
    public init() {}

    public mutating func feed(_ line: String) throws -> ServerEvent? {
        if line.hasPrefix("event:") {
            name = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            return nil
        }
        guard line.hasPrefix("data:") else { return nil }
        let data = Data(line.dropFirst(5).utf8)
        defer { name = "" }
        switch name {
        case "home": return try .home(JSONDecoder().decode(Home.self, from: data))
        case "state": return try .state(JSONDecoder().decode(HomeState.self, from: data))
        default: return nil
        }
    }
}

/// The connection to the lights service. `base` is its root: http://127.0.0.1:8801 locally, the tailnet address on
/// the home server.
public struct LightsAPI: Sendable {
    /// The server sends a keep-alive every 15 s; this long with nothing means the stream is dead.
    static let streamSilence: TimeInterval = 40

    public var base: URL
    public var token: String
    var session: URLSession

    public init(base: URL, token: String, session: URLSession = .shared) {
        self.base = base
        self.token = token
        self.session = session
    }

    private struct ErrorBody: Decodable { var error: String }
    private struct Created: Decodable { var id: String }
    private struct Done: Decodable {}
    private struct Empty: Encodable {}
    private struct SceneBody: Encodable {
        var name: String?
        var groupId: String?
        var lights: [SceneLight.Setting]?
        var saveCurrent: Bool?
    }

    private struct Recall: Encodable { var brightness: Int? }

    public func home() async throws -> Home { try await call("GET", "api/home", body: Empty?.none) }

    public func setGroup(_ id: String, _ change: LightChange) async throws {
        let _: Done = try await call("PUT", "api/groups/\(id)/state", body: change)
    }

    public func setLight(_ id: String, _ change: LightChange) async throws {
        let _: Done = try await call("PUT", "api/lights/\(id)/state", body: change)
    }

    public func allOff() async throws { let _: Done = try await call("POST", "api/all-off", body: Empty()) }

    public func scene(_ id: String) async throws -> SceneDetail { try await call("GET", "api/scenes/\(id)", body: Empty?.none) }

    /// A new scene: from how the room looks now (`lights` nil), or as set light by light.
    public func createScene(name: String, groupId: String, lights: [SceneLight]?) async throws -> String {
        let body = SceneBody(name: name, groupId: groupId, lights: lights?.map(\.setting))
        return try await call("POST", "api/scenes", body: body, as: Created.self).id
    }

    /// `lights` are the ones to set anew; the scene's other lights stay as the bridge holds them.
    public func updateScene(_ id: String, name: String? = nil, lights: [SceneLight]? = nil, saveCurrent: Bool = false) async throws {
        guard name != nil || lights?.isEmpty == false || saveCurrent else { return }
        let body = SceneBody(name: name, lights: lights?.isEmpty == false ? lights?.map(\.setting) : nil, saveCurrent: saveCurrent ? true : nil)
        let _: Done = try await call("PUT", "api/scenes/\(id)", body: body)
    }

    public func deleteScene(_ id: String) async throws { let _: Done = try await call("DELETE", "api/scenes/\(id)", body: Empty()) }

    public func recallScene(_ id: String, brightness: Int? = nil) async throws {
        let _: Done = try await call("POST", "api/scenes/\(id)/recall", body: Recall(brightness: brightness))
    }

    public func createAutomation(_ draft: AutomationDraft) async throws -> String {
        try await call("POST", "api/automations", body: draft.body(creating: true), as: Created.self).id
    }

    /// Sends what differs between `original` (the automation as it was opened) and `draft`; nothing if they match.
    public func updateAutomation(_ id: String, _ draft: AutomationDraft, from original: AutomationDraft) async throws {
        let changes = draft.changes(from: original)
        guard !changes.isEmpty else { return }
        let _: Done = try await call("PUT", "api/automations/\(id)", body: changes)
    }

    public func setAutomation(_ id: String, enabled: Bool) async throws {
        let _: Done = try await call("PUT", "api/automations/\(id)", body: ["enabled": enabled])
    }

    public func deleteAutomation(_ id: String) async throws {
        let _: Done = try await call("DELETE", "api/automations/\(id)", body: Empty())
    }

    private struct OrderBody: Encodable { var list: String; var ids: [String] }

    /// Keeps a list's order on the server, which then tells every open app.
    public func setOrder(_ list: OrderList, _ ids: [String]) async throws {
        let _: Done = try await call("PUT", "api/order", body: OrderBody(list: list.key, ids: ids))
    }

    /// The home, then every change, until the connection drops (which throws).
    public func events() -> AsyncThrowingStream<ServerEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var req = try request("GET", "api/events", body: Empty?.none)
                    req.timeoutInterval = Self.streamSilence
                    let (bytes, response) = try await session.bytes(for: req)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        throw APIError(status: status, message: status == 401 ? "The server doesn't know this device's token." : "The server said \(status).")
                    }
                    var parser = EventParser()
                    for try await line in bytes.lines {
                        if let event = try parser.feed(line) { continuation.yield(event) }
                    }
                    throw APIError(status: 0, message: "The server closed the connection.")
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func request(_ method: String, _ path: String, body: (some Encodable)?) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: base.absoluteString.hasSuffix("/") ? base : base.appendingPathComponent("")) else {
            throw APIError(status: 0, message: "Bad server address.")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = method
        if !token.isEmpty { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { req.httpBody = try JSONEncoder().encode(body) }
        if method != "GET" { req.setValue("application/json", forHTTPHeaderField: "Content-Type") } // the server takes writes only as JSON
        return req
    }

    /// Sends a request, and once more if the connection it went out on was already dead. The server closes a
    /// connection that has been quiet for a while; URLSession finds out only when it writes to it, reports "the
    /// network connection was lost", and does not retry a PUT or POST by itself. Nothing reached the server the first
    /// time, so sending it again is safe.
    static func sendOnce(_ req: URLRequest, _ session: URLSession) async throws -> (Data, URLResponse) {
        do { return try await session.data(for: req) } catch let error as URLError where error.code == .networkConnectionLost {
            return try await session.data(for: req)
        }
    }

    private func call<T: Decodable>(_ method: String, _ path: String, body: (some Encodable)?, as _: T.Type = T.self) async throws -> T {
        let req = try request(method, path, body: body)
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await Self.sendOnce(req, session) } catch {
            throw APIError(status: 0, message: "Can't reach the lights server. \(error.localizedDescription)")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error ?? "The server said \(status)."
            throw APIError(status: status, message: message)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
