import XCTest

/// Taps the real controls in the iPhone app against the made-up home (`scripts/ui-test` starts it on 127.0.0.1) and
/// asks the server what happened, so a pass means the tap reached the lights, not just that the screen changed.
final class LightsUITests: XCTestCase {
    private let server = ProcessInfo.processInfo.environment["LIGHTS_URL"] ?? "http://127.0.0.1:8811"
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-serverURL", server]
        app.launch()
    }

    func testSwitchingARoomOffAndOn() throws {
        let kitchen = app.switches["Kitchen"]
        XCTAssertTrue(kitchen.waitForExistence(timeout: 30))
        XCTAssertEqual(try group("Kitchen")["on"] as? Bool, true)
        kitchen.tap()
        try wait("Kitchen is off on the server") { try self.group("Kitchen")["on"] as? Bool == false }
        kitchen.tap()
        try wait("Kitchen is on again") { try self.group("Kitchen")["on"] as? Bool == true }
    }

    func testAChangeMadeElsewhereShowsUp() throws {
        let hallway = app.switches["Hallway"]
        XCTAssertTrue(hallway.waitForExistence(timeout: 30))
        XCTAssertEqual(hallway.value as? String, "0")
        let id = try XCTUnwrap(group("Hallway")["id"] as? String)
        try send("PUT", "api/groups/\(id)/state", ["on": true, "brightness": 30])
        try wait("the Hallway switch turns on by itself") { hallway.value as? String == "1" }
        XCTAssertTrue(app.staticTexts["30%"].waitForExistence(timeout: 15))
    }

    func testSwitchingASceneOn() throws {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Living room'")).firstMatch.tap()
        let tide = app.buttons["Tide"]
        XCTAssertTrue(tide.waitForExistence(timeout: 30))
        tide.tap()
        try wait("Tide is the Living room's scene on the server") {
            try self.home("scenes").contains { $0["name"] as? String == "Tide" && $0["active"] as? Bool == true }
        }
        XCTAssertTrue(tide.isSelected)
    }

    func testMakingAScene() throws {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Studio'")).firstMatch.tap()
        let new = app.buttons["New scene"]
        XCTAssertTrue(new.waitForExistence(timeout: 30))
        new.tap()
        let name = app.textFields["Scene name"]
        XCTAssertTrue(name.waitForExistence(timeout: 15))
        name.tap()
        name.typeText("Dusk")
        app.buttons["Save"].tap()
        let studio = try group("Studio")
        try wait("the server has a scene called Dusk in the Studio") {
            try self.home("scenes").contains { $0["name"] as? String == "Dusk" && $0["groupId"] as? String == studio["id"] as? String }
        }
        let dusk = try XCTUnwrap(home("scenes").first { $0["name"] as? String == "Dusk" }?["id"] as? String)
        let detail = try JSONSerialization.jsonObject(with: send("GET", "api/scenes/\(dusk)", nil)) as? [String: Any]
        XCTAssertEqual((detail?["lights"] as? [[String: Any]])?.count, (studio["lightIds"] as? [String])?.count)
        XCTAssertTrue(app.buttons["Dusk"].waitForExistence(timeout: 15))
    }

    func testDraggingBrightness() throws {
        let slider = app.sliders["Kitchen brightness"]
        XCTAssertTrue(slider.waitForExistence(timeout: 30))
        XCTAssertEqual(try group("Kitchen")["brightness"] as? Int, 80)
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)))
        try wait("Kitchen is dimmed to about a quarter on the server") {
            let now = try self.group("Kitchen")["brightness"] as? Int ?? 0
            return (15...35).contains(now)
        }
        // From the moment the drag ends the figure stays where it was let go: echoes of earlier points in the drag
        // don't pull it back. Watched for three seconds, through the hold and after it.
        let level = try XCTUnwrap(group("Kitchen")["brightness"] as? Int)
        XCTAssertTrue(app.staticTexts["\(level)%"].waitForExistence(timeout: 15))
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            XCTAssertTrue(app.staticTexts["\(level)%"].exists, "the Kitchen figure moved away from \(level)%")
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertEqual(try group("Kitchen")["brightness"] as? Int, level)
    }

    func testScrollingOverASliderLeavesTheLightsAlone() throws {
        let slider = app.sliders["Studio brightness"]
        XCTAssertTrue(slider.waitForExistence(timeout: 30))
        // An off room's card has no slider.
        XCTAssertFalse(app.sliders["Bedroom brightness"].exists)
        let was = try XCTUnwrap(group("Studio")["brightness"] as? Int)
        // A scroll that starts on a slider, away from where its thumb is, must move the page, not dim the room.
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: -4)))
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(try group("Studio")["brightness"] as? Int, was)
        XCTAssertEqual(try group("Studio")["on"] as? Bool, true)
    }

    func testAllOff() throws {
        let off = app.buttons["All off"]
        XCTAssertTrue(off.waitForExistence(timeout: 30))
        off.tap()
        try wait("every room is off on the server") { try self.home("groups").allSatisfy { $0["on"] as? Bool == false } }
        try wait("All off greys out once the app hears every room is off") { !off.isEnabled }
        // Put the made-up home back for the tests after this one.
        for name in ["Kitchen", "Living room", "Studio"] {
            try send("PUT", "api/groups/\(XCTUnwrap(group(name)["id"] as? String))/state", ["on": true])
        }
        try wait("the rooms are back on") { try self.group("Studio")["on"] as? Bool == true }
    }

    func testSwitchingOneLight() throws {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Living room'")).firstMatch.tap()
        let lamp = app.switches["Floor lamp"]
        XCTAssertTrue(lamp.waitForExistence(timeout: 30))
        let was = lamp.value as? String
        lamp.tap()
        try wait("only the Floor lamp changed on the server") {
            try self.home("lights").first { $0["name"] as? String == "Floor lamp" }?["on"] as? Bool == (was == "0")
        }
        XCTAssertEqual(try group("Living room")["on"] as? Bool, true)
        lamp.tap()
    }

    func testMakingATimer() throws {
        app.tabBars.buttons["Automations"].tap()
        let add = app.buttons["Add"]
        XCTAssertTrue(add.waitForExistence(timeout: 30))
        add.tap()
        app.buttons["Timer"].tap()
        let name = app.textFields["Timer name"]
        XCTAssertTrue(name.waitForExistence(timeout: 15))
        name.tap()
        name.typeText("Tea")
        app.buttons["Save"].tap()
        try wait("the server has a 15 minute timer called Tea") {
            guard let made = try self.home("automations").first(where: { $0["name"] as? String == "Tea" }) else { return false }
            return made["kind"] as? String == "timer" && made["minutes"] as? Int == 15 && made["turnsOff"] as? Bool == true
        }
    }

    func testRenamingAnAutomationChangesNothingElse() throws {
        app.tabBars.buttons["Automations"].tap()
        let before = try automation("Evening")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Evening'")).firstMatch.tap()
        let name = app.textFields["Schedule name"]
        XCTAssertTrue(name.waitForExistence(timeout: 15))
        name.tap()
        name.typeText(" lights")
        app.buttons["Save"].tap()
        try wait("it is called Evening lights on the server") { try self.home("automations").contains { $0["name"] as? String == "Evening lights" } }
        let after = try automation("Evening lights")
        for key in ["at", "days", "sceneId", "fadeMinutes", "groupId", "enabled"] {
            XCTAssertEqual(before[key] as? NSObject, after[key] as? NSObject, key)
        }
    }

    func testDeletingAScene() throws {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Kitchen'")).firstMatch.tap()
        let scenes = try home("scenes").filter { $0["groupId"] as? String == (try? self.group("Kitchen")["id"] as? String) }
        let victim = try XCTUnwrap(scenes.first?["name"] as? String)
        let tile = app.buttons[victim]
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        tile.press(forDuration: 1.2)
        app.buttons["Delete"].tap()
        app.buttons["Delete scene"].firstMatch.tap()
        try wait("the scene is gone from the server") { try !self.home("scenes").contains { $0["name"] as? String == victim && $0["groupId"] as? String == scenes.first?["groupId"] as? String } }
        XCTAssertFalse(tile.waitForExistence(timeout: 1))
    }

    func testPickingAColourAndAWhite() throws {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Studio'")).firstMatch.tap()
        let hue = app.sliders["Colour"]
        XCTAssertTrue(hue.waitForExistence(timeout: 30))
        hue.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: hue.coordinate(withNormalizedOffset: CGVector(dx: 0.36, dy: 0.5)))
        try wait("Studio's lights are green on the server") {
            let shown = try (self.group("Studio")["colors"] as? [String] ?? []).first ?? "#000000"
            let value = UInt32(shown.dropFirst(), radix: 16) ?? 0
            return (value >> 8) & 0xFF > 150 && (value >> 16) & 0xFF < 140 && value & 0xFF < 140
        }
        app.buttons["White"].tap()
        let warmth = app.sliders["Warmth"]
        XCTAssertTrue(warmth.waitForExistence(timeout: 15))
        warmth.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: warmth.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        try wait("Studio's lights are a cool white on the server") {
            let studio = try self.group("Studio")["lightIds"] as? [String] ?? []
            return try self.home("lights").contains { studio.contains($0["id"] as? String ?? "") && ($0["kelvin"] as? Int ?? 0) > 5000 }
        }
    }

    func testEditingAScene() throws {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Living room'")).firstMatch.tap()
        let relax = app.buttons["Relax"]
        XCTAssertTrue(relax.waitForExistence(timeout: 30))
        relax.press(forDuration: 1.2)
        app.buttons["Edit"].tap()
        // The room behind the sheet has a Floor lamp switch too; the sheet's is the one that can be tapped.
        XCTAssertTrue(app.textFields["Scene name"].waitForExistence(timeout: 15))
        let lamp = try XCTUnwrap(app.switches.matching(identifier: "Floor lamp").allElementsBoundByIndex.last(where: \.isHittable))
        XCTAssertEqual(lamp.value as? String, "1")
        lamp.tap()
        XCTAssertEqual(lamp.value as? String, "0")
        // Longer than the server used to keep a quiet connection: the save must still go through.
        Thread.sleep(forTimeInterval: 6)
        app.buttons["Save"].tap()
        let id = try XCTUnwrap(home("scenes").first { $0["name"] as? String == "Relax" }?["id"] as? String)
        let lampID = try XCTUnwrap(home("lights").first { $0["name"] as? String == "Floor lamp" }?["id"] as? String)
        try wait("Relax leaves the Floor lamp off on the server") {
            let detail = try JSONSerialization.jsonObject(with: self.send("GET", "api/scenes/\(id)", nil)) as? [String: Any]
            let lights = detail?["lights"] as? [[String: Any]] ?? []
            return lights.contains { $0["id"] as? String == lampID && $0["on"] as? Bool == false }
        }
    }

    func testMakingASchedule() throws {
        app.tabBars.buttons["Automations"].tap()
        let add = app.buttons["Add"]
        XCTAssertTrue(add.waitForExistence(timeout: 30))
        add.tap()
        app.buttons["Schedule"].tap()
        let name = app.textFields["Schedule name"]
        XCTAssertTrue(name.waitForExistence(timeout: 15))
        name.tap()
        name.typeText("Lunch")
        app.buttons["Sat"].tap()
        app.buttons["Sun"].tap()
        app.buttons["Save"].tap()
        try wait("the server has a weekday schedule called Lunch") {
            guard let made = try self.home("automations").first(where: { $0["name"] as? String == "Lunch" }) else { return false }
            let at = made["at"] as? [String: Any]
            return made["kind"] as? String == "schedule" && (made["days"] as? [String])?.count == 5
                && made["groupId"] is String && at?["hour"] as? Int == 7 && made["turnsOff"] as? Bool == true
        }
        XCTAssertTrue(app.switches["Lunch"].waitForExistence(timeout: 15))
    }

    func testPausingAndEditingAnAutomation() throws {
        app.tabBars.buttons["Automations"].tap()
        let morning = app.switches["Morning"]
        XCTAssertTrue(morning.waitForExistence(timeout: 30))
        morning.tap()
        try wait("Morning is paused on the server") { try self.automation("Morning")["enabled"] as? Bool == false }

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wind down'")).firstMatch.tap()
        // The stepper row is one adjustable element to VoiceOver; its plus is at the row's end.
        let fade = app.descendants(matching: .any)["Dims over"].firstMatch
        XCTAssertTrue(fade.waitForExistence(timeout: 15))
        let before = try XCTUnwrap(automation("Wind down")["fadeMinutes"] as? Int)
        fade.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        app.buttons["Save"].tap()
        try wait("Wind down fades for longer on the server") { try self.automation("Wind down")["fadeMinutes"] as? Int == before + 5 }
    }

    // MARK: Reordering

    func testHoldingARoomAndDraggingItReordersTheRoomsForGood() throws {
        let kitchen = room("Kitchen")
        XCTAssertTrue(kitchen.waitForExistence(timeout: 30))
        let others = try names("groups") { $0["kind"] as? String == "room" }.filter { $0 != "Kitchen" }
        let top = try XCTUnwrap(others.first)
        // One finger: held on the room until reordering starts, then dragged to the top.
        drag(kitchen, hold: 1.0, to: room(top), dy: 0.1)
        try wait("Kitchen is the first room on the server") { try self.names("groups") { $0["kind"] as? String == "room" }.first == "Kitchen" }
        XCTAssertFalse(app.switches["Kitchen"].exists, "switches are put away while reordering")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.switches["Kitchen"].waitForExistence(timeout: 3))
        XCTAssertLessThan(room("Kitchen").frame.minY, room(top).frame.minY)
        // The order is the server's, so it is there after a relaunch.
        app.terminate()
        app.launch()
        XCTAssertTrue(room("Kitchen").waitForExistence(timeout: 30))
        XCTAssertLessThan(room("Kitchen").frame.minY, room(top).frame.minY)
        XCTAssertFalse(app.buttons["Done"].exists)
    }

    func testDraggingByTheGripInReorderMode() throws {
        XCTAssertTrue(room("Studio").waitForExistence(timeout: 30))
        room("Studio").press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 3))
        let rooms = try names("groups") { $0["kind"] as? String == "room" }
        let last = try XCTUnwrap(rooms.last)
        let first = try XCTUnwrap(rooms.first)
        drag(grip(last), hold: 0.1, to: grip(first), dy: 0.2)
        try wait("\(last) is the first room on the server") { try self.names("groups") { $0["kind"] as? String == "room" }.first == last }
        // A tap on a room while reordering doesn't open it.
        room(first).tap()
        XCTAssertTrue(app.buttons["Done"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.switches[first].waitForExistence(timeout: 3))
    }

    func testAnOrderSetElsewhereShowsUp() throws {
        XCTAssertTrue(room("Downstairs").waitForExistence(timeout: 30))
        let zones = try home("groups").filter { $0["kind"] as? String == "zone" }
        let ids = zones.compactMap { $0["id"] as? String }
        try send("PUT", "api/order", ["list": "zones", "ids": Array(ids.reversed())])
        let lastNow = try XCTUnwrap(zones.first?["name"] as? String)
        let firstNow = try XCTUnwrap(zones.last?["name"] as? String)
        try wait("the zones swap places by themselves") { self.room(firstNow).frame.minY < self.room(lastNow).frame.minY }
    }

    func testHoldingAZoneAndDraggingItReordersTheZones() throws {
        XCTAssertTrue(room("Downstairs").waitForExistence(timeout: 30))
        // Another test turns the zones round, so which is second is the server's to say.
        let zones = try names("groups") { $0["kind"] as? String == "zone" }
        let top = try XCTUnwrap(zones.first)
        let second = try XCTUnwrap(zones.dropFirst().first)
        // The zones are under the rooms: bring them clear of the tab bar. From the screen's edge, because a swipe that
        // starts on a brightness slider (as `app.swipeUp()` does here) doesn't move the page.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.75))
            .press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2)),
                // Held at the end so the page stops dead: a page still coasting moves the zone from under the hold.
                withVelocity: .default, thenHoldForDuration: 0.4
            )
        drag(room(second), hold: 1.0, to: room(top), dy: 0.1)
        try wait("\(second) is the first zone on the server") { try self.names("groups") { $0["kind"] as? String == "zone" }.first == second }
        app.buttons["Done"].tap()
        XCTAssertTrue(app.switches[second].waitForExistence(timeout: 3))
        XCTAssertLessThan(room(second).frame.minY, room(top).frame.minY)
    }

    func testReorderingScenesAndLights() throws {
        room("Living room").tap()
        let tide = app.buttons["Tide"]
        XCTAssertTrue(tide.waitForExistence(timeout: 30))
        let living = try XCTUnwrap(group("Living room")["id"] as? String)
        let scenes = try names("scenes") { $0["groupId"] as? String == living }.filter { $0 != "Tide" }
        // Scenes keep their hold menu; reordering is its first item.
        tide.press(forDuration: 1.2)
        app.buttons["Reorder"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 3))
        drag(tide, hold: 0.4, to: app.buttons[try XCTUnwrap(scenes.first)], dy: 0.5)
        try wait("Tide is the Living room's first scene on the server") { try self.names("scenes") { $0["groupId"] as? String == living }.first == "Tide" }
        XCTAssertFalse(app.buttons["New scene"].exists)
        XCTAssertFalse(app.textFields["Scene name"].exists, "letting go of a dragged scene doesn't open it")
        // Lights, by their grips.
        let lights = try (group("Living room")["lightIds"] as? [String] ?? []).map { id in
            try XCTUnwrap(self.home("lights").first { $0["id"] as? String == id }?["name"] as? String)
        }
        let last = try XCTUnwrap(lights.last)
        app.swipeUp()
        drag(grip(last), hold: 0.1, to: grip(try XCTUnwrap(lights.first)), dy: 0.2)
        try wait("\(last) is the Living room's first light on the server") {
            let first = try (self.group("Living room")["lightIds"] as? [String] ?? []).first
            return try self.home("lights").first { $0["id"] as? String == first }?["name"] as? String == last
        }
        app.buttons["Done"].tap()
        XCTAssertTrue(app.switches[last].waitForExistence(timeout: 3))
    }

    func testReorderingSchedulesLeavesTheOtherSectionsAlone() throws {
        app.tabBars.buttons["Automations"].tap()
        let night = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Night off'")).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 30))
        app.swipeUp() // the schedules are the last section: bring them clear of the tab bar
        let before = try names("automations") { $0["kind"] as? String != "schedule" }
        let schedules = try names("automations") { $0["kind"] as? String == "schedule" }.filter { $0 != "Night off" }
        let top = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", try XCTUnwrap(schedules.first))).firstMatch
        drag(night, hold: 1.0, to: top, dy: 0.2)
        try wait("Night off is the first schedule on the server") { try self.names("automations") { $0["kind"] as? String == "schedule" }.first == "Night off" }
        XCTAssertEqual(try names("automations") { $0["kind"] as? String != "schedule" }, before)
        XCTAssertFalse(app.switches["Night off"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.switches["Night off"].waitForExistence(timeout: 3))
    }

    /// One finger: down on `item`, held, moved slowly to `target` and held there a moment before it lifts.
    private func drag(_ item: XCUIElement, hold: TimeInterval, to target: XCUIElement, dy: CGFloat) {
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: hold, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy)), withVelocity: .slow, thenHoldForDuration: 0.3)
    }

    private func room(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    private func grip(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Reorder \(name)")).firstMatch
    }

    private func names(_ key: String, where included: ([String: Any]) -> Bool) throws -> [String] {
        try home(key).filter(included).compactMap { $0["name"] as? String }
    }

    // MARK: The server, asked directly

    private func home(_ key: String) throws -> [[String: Any]] {
        let body = try JSONSerialization.jsonObject(with: send("GET", "api/home", nil)) as? [String: Any]
        return body?[key] as? [[String: Any]] ?? []
    }

    private func group(_ name: String) throws -> [String: Any] {
        try XCTUnwrap(home("groups").first { $0["name"] as? String == name })
    }

    private func automation(_ name: String) throws -> [String: Any] {
        try XCTUnwrap(home("automations").first { $0["name"] as? String == name })
    }

    @discardableResult
    private func send(_ method: String, _ path: String, _ body: [String: Any]?) throws -> Data {
        var request = try URLRequest(url: XCTUnwrap(URL(string: "\(server)/\(path)")))
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var result: Result<Data, Error> = .failure(URLError(.timedOut))
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: request) { data, _, error in
            result = error.map(Result.failure) ?? .success(data ?? Data())
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 30)
        return try result.get()
    }

    private func wait(_ what: String, timeout: TimeInterval = 20, until check: () throws -> Bool) throws {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if try check() { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("Timed out waiting until \(what)")
    }
}
