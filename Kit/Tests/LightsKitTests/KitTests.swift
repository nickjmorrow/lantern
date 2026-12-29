import Foundation
import Testing
@testable import LightsKit

private let homeJSON = """
{"revision":4,"bridgeOnline":true,"sunset":"18:41",
 "groups":[{"id":"living","name":"Living room","kind":"room","archetype":"living_room","on":true,"brightness":65,
   "lightIds":["l-floor","l-ceiling"],"lightsOn":1,"colors":["#FFB45A"],"canColor":true,"canTemperature":true,"kelvinMin":2000,"kelvinMax":6500},
  {"id":"corner","name":"Evening corner","kind":"zone","archetype":"other","on":false,"brightness":0,
   "lightIds":["l-floor"],"lightsOn":0,"colors":[],"canColor":true,"canTemperature":false,"kelvinMin":null,"kelvinMax":null}],
 "lights":[{"id":"l-floor","name":"Floor lamp","roomId":"living","on":true,"brightness":70,"hex":"#FFB45A","kelvin":null,
   "canDim":true,"canColor":true,"canTemperature":true,"kelvinMin":2000,"kelvinMax":6500,"reachable":true},
  {"id":"l-ceiling","name":"Ceiling","roomId":"living","on":false,"brightness":80,"hex":"#FFD7A1","kelvin":2700,
   "canDim":true,"canColor":false,"canTemperature":true,"kelvinMin":2000,"kelvinMax":6500,"reachable":true}],
 "activeSceneIds":["s-relax"],
 "scenes":[{"id":"s-relax","name":"Relax","groupId":"living","active":true,"colors":["#FFB45A"]},
  {"id":"s-read","name":"Read","groupId":"living","active":false,"colors":[]}],
 "automations":[{"id":"a1","name":"Morning","kind":"schedule","kindName":"Schedule","enabled":true,"groupId":"living",
   "at":{"type":"time","hour":7,"minute":0},"days":["sunday","monday"],"fadeMinutes":10,"sceneId":"s-read","turnsOff":false,
   "endBrightness":null,"minutes":null,"summary":"Living room → Read at 07:00","editable":true},
  {"id":"a2","name":"Coming home","kind":"other","kindName":"Coming home","enabled":true,"groupId":null,"at":null,"days":[],
   "fadeMinutes":null,"sceneId":null,"turnsOff":false,"endBrightness":null,"minutes":null,"summary":"Hallway","editable":false}]}
"""

private func sampleHome() throws -> Home { try JSONDecoder().decode(Home.self, from: Data(homeJSON.utf8)) }

private func json(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try String(decoding: encoder.encode(value), as: UTF8.self)
}

@Test func homeDecodesAndSplitsRoomsFromZones() throws {
    let home = try sampleHome()
    #expect(home.rooms.map(\.name) == ["Living room"])
    #expect(home.zones.map(\.name) == ["Evening corner"])
    #expect(home.lights(in: home.groups[0]).map(\.name) == ["Floor lamp", "Ceiling"])
    #expect(home.scenes(in: "living").count == 2)
    #expect(home.automations.map(\.kind) == [.schedule, .other])
    #expect(home.groups[0].status == "1 of 2 lights on")
    #expect(home.groups[1].status == "Off")
}

@Test func aNewerStateReplacesLightsAndMarksTheSceneThatIsOn() throws {
    var home = try sampleHome()
    var state = home.state
    state.revision = 5
    state.groups[0].brightness = 20
    state.lights[1].on = true
    state.activeSceneIds = ["s-read"]
    home.apply(state)
    #expect(home.revision == 5)
    #expect(home.groups[0].brightness == 20)
    #expect(home.lights[1].on)
    #expect(home.scenes.map(\.active) == [false, true])
}

@Test func aSliderBeingDraggedKeepsItsPlaceWhileTheRestUpdates() throws {
    var home = try sampleHome()
    home.groups[0].brightness = 90 // where the finger is
    var state = home.state
    state.groups[0].brightness = 40 // the echo of an earlier point in the drag
    state.groups[0].lightsOn = 2
    state.lights[0].brightness = 33
    home.apply(state, holding: ["living"])
    #expect(home.groups[0].brightness == 90)
    #expect(home.groups[0].lightsOn == 2)
    #expect(home.lights[0].brightness == 33)
}

@Test func theEventStreamIsReadLineByLine() throws {
    var parser = EventParser()
    let oneLine = homeJSON.replacingOccurrences(of: "\n", with: "")
    #expect(try parser.feed(": ping") == nil)
    #expect(try parser.feed("event: home") == nil)
    guard case let .home(home)? = try parser.feed("data: " + oneLine) else { Issue.record("no home event"); return }
    #expect(home.groups.count == 2)
    #expect(try parser.feed("event: state") == nil)
    let state = try json(home.state)
    #expect(try parser.feed("data: " + state) == .state(home.state))
    #expect(try parser.feed("data: " + state) == nil) // a data line with no event name before it
    #expect(try parser.feed("event: other") == nil)
    #expect(try parser.feed("data: {}") == nil)
    #expect(throws: (any Error).self) {
        _ = try parser.feed("event: state")
        return try parser.feed("data: not json")
    }
}

@Test func aLightChangeSendsOnlyWhatWasSetAndLaterChangesWin() throws {
    #expect(try json(LightChange(brightness: 40)) == #"{"brightness":40}"#)
    #expect(try json(LightChange(on: false)) == #"{"on":false}"#)
    let merged = LightChange(on: true, brightness: 10, kelvin: 2700).merging(LightChange(brightness: 55, color: "#FF0000"))
    #expect(merged == LightChange(on: true, brightness: 55, color: "#FF0000"))
    #expect(merged.merging(LightChange(kelvin: 4000)) == LightChange(on: true, brightness: 55, kelvin: 4000))
}

@Test func anAutomationDraftSendsOnlyItsKindsFields() throws {
    var schedule = AutomationDraft(kind: .schedule, groupId: "living")
    schedule.name = " Dusk "
    schedule.at = TimePoint(type: "sunset")
    schedule.days = ["friday", "monday"]
    #expect(try json(schedule.body(creating: true)) ==
        #"{"at":{"hour":7,"minute":0,"type":"sunset"},"days":["monday","friday"],"fadeMinutes":null,"groupId":"living","kind":"schedule","name":"Dusk","sceneId":null}"#)
    schedule.sceneId = "s-relax"
    schedule.fadeMinutes = 5
    #expect(try json(schedule.body(creating: false)) ==
        #"{"at":{"hour":7,"minute":0,"type":"sunset"},"days":["monday","friday"],"fadeMinutes":5,"name":"Dusk","sceneId":"s-relax"}"#)

    var wake = AutomationDraft(kind: .wakeUp, groupId: "bedroom")
    wake.name = "Rise"
    wake.days = ["monday"]
    wake.endBrightness = 80
    #expect(try json(wake.body(creating: false)) == #"{"at":{"hour":7,"minute":0,"type":"time"},"days":["monday"],"endBrightness":80,"fadeMinutes":30,"name":"Rise"}"#)

    var timer = AutomationDraft(kind: .timer, groupId: "kitchen")
    timer.name = "Tea"
    timer.minutes = 4
    #expect(try json(timer.body(creating: true)) == #"{"groupId":"kitchen","kind":"timer","minutes":4,"name":"Tea","sceneId":null}"#)
    #expect(AutomationDraft(kind: .goToSleep, groupId: "b").at == TimePoint(hour: 22, minute: 30))
}

@Test func aDraftSaysWhatStopsItBeingSaved() {
    var draft = AutomationDraft(kind: .schedule, groupId: "")
    #expect(draft.problem == "Give it a name.")
    draft.name = String(repeating: "x", count: 33)
    #expect(draft.problem == "Names are at most 32 characters.")
    draft.name = "Dusk"
    #expect(draft.problem == "Pick a room or zone.")
    draft.groupId = "living"
    draft.days = []
    #expect(draft.problem == "Pick at least one day.")
    draft.kind = .timer
    #expect(draft.problem == nil)
}

@Test func editingAnAutomationStartsFromWhatItIs() throws {
    let home = try sampleHome()
    let draft = AutomationDraft(editing: home.automations[0])
    #expect(draft.name == "Morning")
    #expect(draft.days == ["monday", "sunday"]) // Monday first, however the bridge ordered them
    #expect(draft.fadeMinutes == 10)
    #expect(draft.sceneId == "s-read")
}

@Test func anEditSendsOnlyWhatChanged() throws {
    let home = try sampleHome()
    let opened = AutomationDraft(editing: home.automations[0])
    var draft = opened
    #expect(draft.changes(from: opened).isEmpty)
    draft.name = "Early"
    #expect(try json(draft.changes(from: opened)) == #"{"name":"Early"}"#) // the time, days, fade and scene are left alone
    draft.at.minute = 15
    #expect(Set(draft.changes(from: opened).keys) == ["name", "at"])
}

@Test func anAutomationWithNoDaysMayKeepNone() throws {
    var once = try sampleHome().automations[0]
    once.days = []
    var draft = AutomationDraft(editing: once)
    #expect(draft.days.isEmpty)
    #expect(draft.problem == nil)
    draft.name = "Once"
    #expect(draft.changes(from: AutomationDraft(editing: once)).keys.contains("days") == false)
    #expect(AutomationDraft(kind: .schedule, groupId: "living").mayHaveNoDays == false)
}

@Test func aSceneLightIsSentAsColourOrWhiteNeverBoth() throws {
    #expect(try json(SceneLight(id: "a", on: true, brightness: 40, hex: "#FF0000").setting) == ##"{"brightness":40,"color":"#FF0000","id":"a","on":true}"##)
    #expect(try json(SceneLight(id: "a", on: true, brightness: 40, hex: "#FFD7A1", kelvin: 2700).setting) == ##"{"brightness":40,"id":"a","kelvin":2700,"on":true}"##)
    #expect(try json(SceneLight(id: "a", on: false, brightness: 40, hex: "#FF0000").setting) == ##"{"id":"a","on":false}"##)
}

@Test func coloursForThePickers() {
    #expect(LightColor.hex(hue: 0) == "#FF0000")
    #expect(LightColor.hex(hue: 1.0 / 3) == "#00FF00")
    #expect(LightColor.hex(hue: 2.0 / 3) == "#0000FF")
    #expect(LightColor.hex(hue: 0, saturation: 0) == "#FFFFFF")
    #expect(abs((LightColor.hue(ofHex: "#00FF00") ?? 0) - 1.0 / 3) < 0.001)
    #expect(abs((LightColor.hue(ofHex: LightColor.hex(hue: 0.8)) ?? 0) - 0.8) < 0.01)
    #expect(LightColor.hue(ofHex: "#808080") == nil)
    #expect(LightColor.hue(ofHex: "nope") == nil)
    #expect(LightColor.hex(kelvin: 7000).hasSuffix("FF"))
    #expect(LightColor.hex(kelvin: 2000).hasPrefix("#FF"))
    #expect(LightColor.kelvin(at: 0, in: 2000...6500) == 2000)
    #expect(LightColor.kelvin(at: 1, in: 2000...6500) == 6500)
    #expect(LightColor.kelvin(at: 0.5, in: 2000...6500) == 4250)
    #expect(LightColor.fraction(ofKelvin: 4250, in: 2000...6500) == 0.5)
    #expect(LightColor.fraction(ofKelvin: 9000, in: 2000...6500) == 1)
}

@Test func requestsCarryTheTokenAndWritesAreJSON() throws {
    let api = LightsAPI(base: URL(string: "http://127.0.0.1:8801")!, token: "abc")
    let put = try api.request("PUT", "api/groups/living/state", body: LightChange(on: true))
    #expect(put.url?.absoluteString == "http://127.0.0.1:8801/api/groups/living/state")
    #expect(put.value(forHTTPHeaderField: "Authorization") == "Bearer abc")
    #expect(put.value(forHTTPHeaderField: "Content-Type") == "application/json")
    let get = try LightsAPI(base: URL(string: "https://host.example:8465/")!, token: "").request("GET", "api/home", body: String?.none)
    #expect(get.url?.absoluteString == "https://host.example:8465/api/home")
    #expect(get.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(get.value(forHTTPHeaderField: "Content-Type") == nil)
}

@MainActor @Test func aDragSendsTheNewestValueNotAQueue() async {
    var sent: [Int] = []
    var release: CheckedContinuation<Void, Never>?
    let sender = LatestSender<String, LightChange>(merge: { $0.merging($1) }, send: { _, change in
        sent.append(change.brightness ?? -1)
        if sent.count == 1 { await withCheckedContinuation { release = $0 } }
    })
    sender.submit("living", LightChange(brightness: 10))
    while release == nil { await Task.yield() }
    for value in [20, 30, 40] { sender.submit("living", LightChange(brightness: value)) }
    release?.resume()
    while !sender.isIdle { await Task.yield() }
    #expect(sent == [10, 40])
}

/// Fails the first request with "the network connection was lost", as a connection the server closed does.
class DroppedOnce: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var seen = 0

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.seen += 1
        guard Self.seen > 1, let url = request.url, let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Test func aWriteOnADeadConnectionIsSentAgain() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [DroppedOnce.self]
    DroppedOnce.seen = 0
    let api = LightsAPI(base: URL(string: "http://127.0.0.1:8801")!, token: "", session: URLSession(configuration: config))
    try await api.setGroup("kitchen", LightChange(on: false))
    #expect(DroppedOnce.seen == 2)
}

@Test func aMovedRowLandsWhereItWasDropped() {
    let ids = ["a", "b", "c", "d"]
    #expect(Ordering.moved(ids, from: [0], to: 3) == ["b", "c", "a", "d"])
    #expect(Ordering.moved(ids, from: [3], to: 0) == ["d", "a", "b", "c"])
    #expect(Ordering.moved(ids, from: [1], to: 1) == ids)
    #expect(Ordering.moved(ids, from: [0, 2], to: 4) == ["b", "d", "a", "c"])
    #expect(Ordering.moved(ids, from: [9], to: 99) == ids)
}

@Test func oneSectionsOrderIsWovenIntoTheWholeList() {
    let all = ["timer", "wake", "s1", "sleep", "s2", "s3"]
    #expect(Ordering.weave(["s3", "s1", "s2"], into: all) == ["timer", "wake", "s3", "sleep", "s1", "s2"])
    #expect(Ordering.weave(["gone", "s2", "s1"], into: ["s1", "x", "s2"]) == ["s2", "x", "s1"])
}

@Test func aListIsReorderedHereAsTheServerWill() throws {
    var home = try sampleHome()
    #expect(home.ids(of: .scenes(groupId: "living")) == ["s-relax", "s-read"])
    home.reorder(.scenes(groupId: "living"), ["s-read", "s-relax"])
    #expect(home.scenes.map(\.id) == ["s-read", "s-relax"])
    home.reorder(.lights(groupId: "living"), ["l-ceiling"])
    #expect(home.lights(in: home.groups[0]).map(\.name) == ["Ceiling", "Floor lamp"])
    home.reorder(.automations, ["a2", "a1"])
    #expect(home.automations.map(\.id) == ["a2", "a1"])
    home.reorder(.rooms, ["living"])
    home.reorder(.zones, ["corner"])
    #expect(home.groups.map(\.id) == ["living", "corner"])
    #expect(OrderList.lights(groupId: "living").key == "lights:living")
}

@Test func aNewStateKeepsTheOrderTheServerSends() throws {
    var home = try sampleHome()
    var state = home.state
    state.groups[0].lightIds.reverse()
    home.apply(state)
    #expect(home.lights(in: home.groups[0]).map(\.name) == ["Ceiling", "Floor lamp"])
}
