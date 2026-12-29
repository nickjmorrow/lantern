import json
import tempfile
import unittest
from pathlib import Path

from lights.order import OrderStore
from lights.serve import build
from starlette.testclient import TestClient

JSON = {"Content-Type": "application/json"}


class OrderTests(unittest.TestCase):
    def setUp(self):
        self.file = Path(tempfile.mkdtemp()) / "order.json"
        self.client = self.start()

    def start(self) -> TestClient:
        client = TestClient(build("sample", None, self.file))
        client.__enter__()
        self.addCleanup(client.__exit__, None, None, None)
        return client

    def home(self, client=None) -> dict:
        return (client or self.client).get("/api/home").json()

    def put(self, name, ids):
        return self.client.put("/api/order", headers=JSON, content=json.dumps({"list": name, "ids": ids}))

    def names(self, kind, client=None) -> list[str]:
        return [g["name"] for g in self.home(client)["groups"] if g["kind"] == kind]

    def test_with_no_order_lists_go_by_name_rooms_before_zones(self):
        self.assertEqual(self.names("room"), ["Bedroom", "Hallway", "Kitchen", "Living room", "Studio"])
        self.assertEqual([g["kind"] for g in self.home()["groups"]], ["room"] * 5 + ["zone"] * 2)

    def test_rooms_keep_his_order_and_unplaced_ones_follow_by_name(self):
        self.assertEqual(self.put("rooms", ["studio", "kitchen"]).status_code, 200)
        self.assertEqual(self.names("room"), ["Studio", "Kitchen", "Bedroom", "Hallway", "Living room"])
        self.assertEqual(self.names("zone"), ["Downstairs", "Evening corner"])
        self.put("zones", ["corner", "downstairs"])
        self.assertEqual(self.names("zone"), ["Evening corner", "Downstairs"])

    def test_the_order_is_still_there_after_a_restart(self):
        self.put("rooms", ["studio", "kitchen"])
        self.assertEqual(self.names("room", self.start())[:2], ["Studio", "Kitchen"])
        self.assertEqual(json.loads(self.file.read_text()), {"rooms": ["studio", "kitchen"]})

    def test_a_light_changing_does_not_undo_the_order(self):
        self.put("rooms", ["studio", "kitchen"])
        self.client.put("/api/groups/kitchen/state", headers=JSON, content=json.dumps({"on": False}))
        self.assertEqual(self.names("room")[:2], ["Studio", "Kitchen"])

    def test_a_rooms_lights_and_scenes_and_the_automations_keep_their_order(self):
        home = self.home()
        living = next(g for g in home["groups"] if g["id"] == "living")
        lights = list(reversed(living["lightIds"]))
        scenes = [s["id"] for s in home["scenes"] if s["groupId"] == "living"]
        automations = [a["id"] for a in home["automations"]]
        self.put("lights:living", lights)
        self.put("scenes:living", list(reversed(scenes)))
        self.put("automations", list(reversed(automations)))
        after = self.home()
        self.assertEqual(next(g for g in after["groups"] if g["id"] == "living")["lightIds"], lights)
        self.assertEqual([s["id"] for s in after["scenes"] if s["groupId"] == "living"], list(reversed(scenes)))
        self.assertEqual([a["id"] for a in after["automations"]], list(reversed(automations)))
        other = [s["id"] for s in home["scenes"] if s["groupId"] == "kitchen"]
        self.assertEqual([s["id"] for s in after["scenes"] if s["groupId"] == "kitchen"], other)

    def test_every_open_app_hears_a_new_order(self):
        before = self.home()["revision"]
        self.put("rooms", ["studio"])
        self.assertGreater(self.home()["revision"], before)

    def test_what_is_refused(self):
        for name, ids in (
            ("shoes", ["a"]),
            ("lights:", ["a"]),
            ("rooms", "studio"),
            ("rooms", ["studio", "studio"]),
            ("rooms", ["no spaces"]),
            ("rooms", [1]),
            ("rooms", ["x"] * 501),
        ):
            self.assertEqual(self.put(name, ids).status_code, 400, (name, ids))
        self.assertEqual(self.put("lights:nowhere", ["a"]).status_code, 404)
        self.assertEqual(self.names("room")[0], "Bedroom")

    def test_an_order_that_cannot_be_saved_is_refused_and_not_shown(self):
        self.file.mkdir()  # a folder where the file should be: the rename fails
        self.assertEqual(self.put("rooms", ["studio"]).status_code, 400)
        self.assertEqual(self.names("room")[0], "Bedroom")

    def test_a_broken_order_file_is_left_alone_and_the_lists_go_by_name(self):
        self.file.write_text("{not json")
        store = OrderStore(self.file)
        self.assertEqual((store.lists, store.problem), ({}, "JSONDecodeError"))
        store.set("rooms", ["studio"])
        self.assertEqual(self.file.read_text(), "{not json")
