import Foundation

/// A list whose order he can set. The server keeps each one's order, so every device shows the same.
public enum OrderList: Hashable, Sendable {
    case rooms
    case zones
    case automations
    case lights(groupId: String)
    case scenes(groupId: String)

    /// The list's name on the server.
    public var key: String {
        switch self {
        case .rooms: "rooms"
        case .zones: "zones"
        case .automations: "automations"
        case let .lights(groupId): "lights:\(groupId)"
        case let .scenes(groupId): "scenes:\(groupId)"
        }
    }
}

public enum Ordering {
    /// `ids` with the rows at `offsets` moved to sit before `destination`, as a list's move reports it.
    public static func moved(_ ids: [String], from offsets: IndexSet, to destination: Int) -> [String] {
        let moving = offsets.sorted().filter(ids.indices.contains).map { ids[$0] }
        let before = ids.prefix(max(0, min(destination, ids.count))).filter { !moving.contains($0) }
        let after = ids.dropFirst(max(0, min(destination, ids.count))).filter { !moving.contains($0) }
        return before + moving + after
    }

    /// `all` with the members of `part` put in `part`'s order, each staying in a place a member held before. This is
    /// how one section's new order (the schedules) becomes the order of the whole list (every automation).
    public static func weave(_ part: [String], into all: [String]) -> [String] {
        let members = Set(part)
        var next = part.filter(all.contains).makeIterator()
        return all.map { members.contains($0) ? next.next() ?? $0 : $0 }
    }

    /// `items` with those matching `included` put in the order of `ids`, in the places they held between them.
    /// A matching item `ids` doesn't name keeps its turn after the named ones.
    static func arranged<Item: Identifiable>(_ items: [Item], by ids: [String], where included: (Item) -> Bool = { _ in true }) -> [Item]
        where Item.ID == String {
        let place = Dictionary(ids.enumerated().map { ($1, $0) }) { first, _ in first }
        let chosen = items.enumerated().filter { included($0.element) }
        let sorted = chosen.sorted { (place[$0.element.id] ?? Int.max, $0.offset) < (place[$1.element.id] ?? Int.max, $1.offset) }
        var result = items
        for (slot, item) in zip(chosen.map(\.offset), sorted.map(\.element)) { result[slot] = item }
        return result
    }
}

public extension Home {
    /// The ids of a list as it stands now.
    func ids(of list: OrderList) -> [String] {
        switch list {
        case .rooms: rooms.map(\.id)
        case .zones: zones.map(\.id)
        case .automations: automations.map(\.id)
        case let .lights(groupId): group(groupId)?.lightIds ?? []
        case let .scenes(groupId): scenes(in: groupId).map(\.id)
        }
    }

    /// Puts a list in a new order here, as the server will once it has it.
    mutating func reorder(_ list: OrderList, _ ids: [String]) {
        switch list {
        case .rooms: groups = Ordering.arranged(groups, by: ids) { !$0.isZone }
        case .zones: groups = Ordering.arranged(groups, by: ids) { $0.isZone }
        case .automations: automations = Ordering.arranged(automations, by: ids)
        case let .scenes(groupId): scenes = Ordering.arranged(scenes, by: ids) { $0.groupId == groupId }
        case let .lights(groupId):
            guard let index = groups.firstIndex(where: { $0.id == groupId }) else { return }
            let place = Dictionary(ids.enumerated().map { ($1, $0) }) { first, _ in first }
            let held = groups[index].lightIds
            groups[index].lightIds = held.enumerated().sorted { (place[$0.element] ?? Int.max, $0.offset) < (place[$1.element] ?? Int.max, $1.offset) }.map(\.element)
        }
    }
}
