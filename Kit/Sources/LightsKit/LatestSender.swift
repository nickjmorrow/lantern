import Foundation

/// Sends changes to the server one at a time per target, always the newest. While a send is on its way, later changes
/// to the same target pile into one; it goes out when the first returns. A slider drag therefore costs as many
/// requests as the server can answer, never a queue of stale ones, and the last position always arrives.
@MainActor
public final class LatestSender<Key: Hashable & Sendable, Value: Sendable> {
    private let merge: (Value, Value) -> Value
    private let send: (Key, Value) async -> Void
    private var waiting: [Key: Value] = [:]
    private var busy: Set<Key> = []

    public init(merge: @escaping (Value, Value) -> Value, send: @escaping (Key, Value) async -> Void) {
        self.merge = merge
        self.send = send
    }

    public var isIdle: Bool { busy.isEmpty && waiting.isEmpty }

    public func submit(_ key: Key, _ value: Value) {
        if busy.contains(key) {
            waiting[key] = waiting[key].map { merge($0, value) } ?? value
            return
        }
        busy.insert(key)
        Task {
            var next: Value? = value
            while let value = next {
                await send(key, value)
                next = waiting.removeValue(forKey: key)
            }
            busy.remove(key)
        }
    }
}
