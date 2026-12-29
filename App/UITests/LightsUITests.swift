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
        XCTAssertTrue(kitchen.waitForExistence(timeout: 10))
        XCTAssertEqual(try group("Kitchen")["on"] as? Bool, true)
        kitchen.tap()
        try wait("Kitchen is off on the server") { try self.group("Kitchen")["on"] as? Bool == false }
        kitchen.tap()
        try wait("Kitchen is on again") { try self.group("Kitchen")["on"] as? Bool == true }
    }

    func testAChangeMadeElsewhereShowsUp() throws {
        let hallway = app.switches["Hallway"]
        XCTAssertTrue(hallway.waitForExistence(timeout: 10))
        XCTAssertEqual(hallway.value as? String, "0")
        let id = try XCTUnwrap(group("Hallway")["id"] as? String)
        try send("PUT", "api/groups/\(id)/state", ["on": true, "brightness": 30])
        try wait("the Hallway switch turns on by itself") { hallway.value as? String == "1" }
        XCTAssertTrue(app.staticTexts["30%"].waitForExistence(timeout: 5))
    }

    func testSwitchingASceneOn() throws {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Living room'")).firstMatch.tap()
        let tide = app.buttons["Tide"]
        XCTAssertTrue(tide.waitForExistence(timeout: 10))
        tide.tap()
        try wait("Tide is the Living room's scene on the server") {
            try self.home("scenes").contains { $0["name"] as? String == "Tide" && $0["active"] as? Bool == true }
        }
        XCTAssertTrue(tide.isSelected)
    }

    func testMakingAScene() throws {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Studio'")).firstMatch.tap()
        let new = app.buttons["New scene"]
        XCTAssertTrue(new.waitForExistence(timeout: 10))
        new.tap()
        let name = app.textFields["Scene name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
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
        XCTAssertTrue(app.buttons["Dusk"].waitForExistence(timeout: 5))
    }

    func testDraggingBrightness() throws {
        let slider = app.sliders["Kitchen brightness"]
        XCTAssertTrue(slider.waitForExistence(timeout: 10))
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
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            XCTAssertTrue(app.staticTexts["\(level)%"].exists, "the Kitchen figure moved away from \(level)%")
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertEqual(try group("Kitchen")["brightness"] as? Int, level)
    }

    func testScrollingOverASliderLeavesTheLightsAlone() throws {
        let slider = app.sliders["Bedroom brightness"]
        XCTAssertTrue(slider.waitForExistence(timeout: 10))
        XCTAssertEqual(try group("Bedroom")["on"] as? Bool, false)
        // A scroll that starts on an off room's slider must move the page, not switch the room on.
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: -4)))
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(try group("Bedroom")["on"] as? Bool, false)
    }

    func testAllOff() throws {
        let off = app.buttons["All off"]
        XCTAssertTrue(off.waitForExistence(timeout: 10))
        off.tap()
        try wait("every room is off on the server") { try self.home("groups").allSatisfy { $0["on"] as? Bool == false } }
        XCTAssertFalse(off.isEnabled)
        // Put the made-up home back for the tests after this one.
        for name in ["Kitchen", "Living room", "Studio"] {
            try send("PUT", "api/groups/\(XCTUnwrap(group(name)["id"] as? String))/state", ["on": true])
        }
        try wait("the rooms are back on") { try self.group("Studio")["on"] as? Bool == true }
    }

    func testSwitchingOneLight() throws {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Living room'")).firstMatch.tap()
        let lamp = app.switches["Floor lamp"]
        XCTAssertTrue(lamp.waitForExistence(timeout: 10))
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
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        app.buttons["Timer"].tap()
        let name = app.textFields["Timer name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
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
        XCTAssertTrue(name.waitForExistence(timeout: 5))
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
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.press(forDuration: 1.2)
        app.buttons["Delete"].tap()
        app.buttons["Delete scene"].firstMatch.tap()
        try wait("the scene is gone from the server") { try !self.home("scenes").contains { $0["name"] as? String == victim && $0["groupId"] as? String == scenes.first?["groupId"] as? String } }
        XCTAssertFalse(tile.waitForExistence(timeout: 1))
    }

    func testPickingAColourAndAWhite() throws {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Studio'")).firstMatch.tap()
        let hue = app.sliders["Colour"]
        XCTAssertTrue(hue.waitForExistence(timeout: 10))
        hue.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: hue.coordinate(withNormalizedOffset: CGVector(dx: 0.36, dy: 0.5)))
        try wait("Studio's lights are green on the server") {
            let shown = try (self.group("Studio")["colors"] as? [String] ?? []).first ?? "#000000"
            let value = UInt32(shown.dropFirst(), radix: 16) ?? 0
            return (value >> 8) & 0xFF > 150 && (value >> 16) & 0xFF < 140 && value & 0xFF < 140
        }
        app.buttons["White"].tap()
        let warmth = app.sliders["Warmth"]
        XCTAssertTrue(warmth.waitForExistence(timeout: 5))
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
        XCTAssertTrue(relax.waitForExistence(timeout: 10))
        relax.press(forDuration: 1.2)
        app.buttons["Edit"].tap()
        // The room behind the sheet has a Floor lamp switch too; the sheet's is the one that can be tapped.
        XCTAssertTrue(app.textFields["Scene name"].waitForExistence(timeout: 5))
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
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        app.buttons["Schedule"].tap()
        let name = app.textFields["Schedule name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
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
        XCTAssertTrue(app.switches["Lunch"].waitForExistence(timeout: 5))
    }

    func testPausingAndEditingAnAutomation() throws {
        app.tabBars.buttons["Automations"].tap()
        let morning = app.switches["Morning"]
        XCTAssertTrue(morning.waitForExistence(timeout: 10))
        morning.tap()
        try wait("Morning is paused on the server") { try self.automation("Morning")["enabled"] as? Bool == false }

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wind down'")).firstMatch.tap()
        // The stepper row is one adjustable element to VoiceOver; its plus is at the row's end.
        let fade = app.descendants(matching: .any)["Dims over"].firstMatch
        XCTAssertTrue(fade.waitForExistence(timeout: 5))
        let before = try XCTUnwrap(automation("Wind down")["fadeMinutes"] as? Int)
        fade.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        app.buttons["Save"].tap()
        try wait("Wind down fades for longer on the server") { try self.automation("Wind down")["fadeMinutes"] as? Int == before + 5 }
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
        wait(for: [done], timeout: 10)
        return try result.get()
    }

    private func wait(_ what: String, timeout: TimeInterval = 8, until check: () throws -> Bool) throws {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if try check() { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("Timed out waiting until \(what)")
    }
}
