import json
import os
import tempfile
import time
import unittest
from pathlib import Path

from lights import sample
from lights.api import TokenFile, make_app
from lights.fake_bridge import FakeBridge
from lights.serve import build
from lights.service import Lights
from starlette.testclient import TestClient

JSON = {"Content-Type": "application/json"}


class ApiTests(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(build("sample", None))
        self.client.__enter__()
        self.addCleanup(self.client.__exit__, None, None, None)

    def home(self) -> dict:
        return self.client.get("/api/home").json()

    def until(self, check):
        for _ in range(200):
            if check(self.home()):
                return
            time.sleep(0.01)
        self.fail("never happened")

    def test_home_and_health(self):
        home = self.home()
        self.assertEqual(
            (len(home["groups"]), len(home["lights"]), len(home["scenes"]), home["sunset"]), (7, 11, 13, "18:41")
        )
        self.assertEqual(self.client.get("/health").json()["bridgeOnline"], True)

    def test_a_room_a_light_and_all_off(self):
        self.assertEqual(
            self.client.put("/api/groups/hallway/state", json={"on": True, "brightness": 25}).json(), {"ok": True}
        )
        self.until(lambda h: next(g for g in h["groups"] if g["id"] == "hallway")["brightness"] == 25)
        self.client.put("/api/lights/l-desk/state", json={"color": "#00ff00"})
        self.until(lambda h: next(l for l in h["lights"] if l["id"] == "l-desk")["hex"] == "#00FF00")
        self.client.post("/api/all-off", headers=JSON)
        self.until(lambda h: not any(l["on"] for l in h["lights"]))

    def test_scenes_from_start_to_finish(self):
        made = self.client.post("/api/scenes", json={"name": "Movie", "groupId": "living"}).json()["id"]
        self.assertEqual(self.client.get(f"/api/scenes/{made}").json()["name"], "Movie")
        self.client.put(f"/api/scenes/{made}", json={"name": "Film", "lights": [{"id": "l-floor", "brightness": 10}]})
        detail = self.client.get(f"/api/scenes/{made}").json()  # only the named light changed
        self.assertEqual(detail["lights"][0]["brightness"], 10)
        self.assertEqual((detail["name"], [l["on"] for l in detail["lights"]]), ("Film", [True, True, True, False]))
        self.client.post(f"/api/scenes/{made}/recall", json={})
        self.until(lambda h: h["activeSceneIds"] == [made])
        self.assertEqual(self.client.delete(f"/api/scenes/{made}", headers=JSON).status_code, 200)
        self.assertEqual(self.client.get(f"/api/scenes/{made}").status_code, 404)

    def test_automations_from_start_to_finish(self):
        body = {
            "kind": "schedule",
            "name": "Dusk",
            "groupId": "living",
            "at": {"type": "sunset"},
            "days": ["monday"],
            "sceneId": "s-relax",
        }
        made = self.client.post("/api/automations", json=body).json()["id"]
        self.assertEqual(
            self.client.put(
                f"/api/automations/{made}", json={"enabled": False, "days": ["monday", "friday"]}
            ).status_code,
            200,
        )
        dusk = next(a for a in self.home()["automations"] if a["id"] == made)
        self.assertEqual(
            (dusk["enabled"], dusk["days"], dusk["summary"]),
            (False, ["monday", "friday"], "Living room → Relax at sunset on Monday, Friday"),
        )
        self.assertEqual(self.client.delete(f"/api/automations/{made}", headers=JSON).status_code, 200)
        self.assertNotIn(made, [a["id"] for a in self.home()["automations"]])

    def test_what_is_refused(self):
        put = self.client.put
        self.assertEqual(
            put("/api/groups/hallway/state", content="on=true", headers={"Content-Type": "text/plain"}).status_code, 415
        )
        self.assertEqual(self.client.post("/api/all-off").status_code, 415)
        self.assertEqual(
            put("/api/groups/hallway/state", json={"on": True}, headers={"Origin": "https://evil.example"}).status_code,
            403,
        )
        self.assertEqual(
            put("/api/groups/hallway/state", json={"on": True}, headers={"Sec-Fetch-Site": "cross-site"}).status_code,
            403,
        )
        self.assertEqual(
            put("/api/groups/hallway/state", json={"on": True, "effect": "fire"}).json(),
            {"error": "Unknown field: effect."},
        )
        self.assertEqual(put("/api/groups/hallway/state", content="{", headers=JSON).status_code, 400)
        self.assertEqual(put("/api/groups/hallway/state", content="[1]", headers=JSON).status_code, 400)
        self.assertEqual(
            put("/api/groups/hallway/state", content=b"{" + b" " * 70_000 + b"}", headers=JSON).status_code, 400
        )
        self.assertEqual(put("/api/groups/nowhere/state", json={"on": True}).status_code, 404)
        self.assertEqual(
            put("/api/lights/l-hall/state", json={"color": "#ff0000"}).json(),
            {"error": "That light can't show colours."},
        )
        self.assertEqual(self.client.get("/api/nothing").status_code, 404)


class TokenTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.path = Path(self.dir.name) / "tokens.json"
        self.path.write_text(json.dumps({"s3cret-token": "test phone"}))
        fake = FakeBridge(sample.resources())
        self.client = TestClient(make_app(Lights(fake.bridge()), TokenFile(self.path)))

    def test_every_route_needs_a_token(self):
        for method, path in (
            ("GET", "/health"),
            ("GET", "/api/home"),
            ("GET", "/api/events"),
            ("POST", "/api/all-off"),
            ("PUT", "/api/groups/living/state"),
        ):
            self.assertEqual(self.client.request(method, path, headers=JSON).status_code, 401, path)
            self.assertEqual(
                self.client.request(method, path, headers={**JSON, "Authorization": "Bearer wrong"}).status_code,
                401,
                path,
            )
        self.assertEqual(self.client.get("/health", headers={"Authorization": "Bearer s3cret-token"}).status_code, 200)

    def test_a_new_device_works_without_a_restart_and_a_broken_file_refuses_everyone(self):
        old = {"Authorization": "Bearer s3cret-token"}
        self.path.write_text(json.dumps({"s3cret-token": "test phone", "another-token": "test mac"}))
        os.utime(self.path, ns=(1, 1))
        self.assertEqual(self.client.get("/health", headers={"Authorization": "Bearer another-token"}).status_code, 200)
        self.path.write_text("not json")
        self.assertEqual(self.client.get("/health", headers=old).status_code, 401)
        self.path.unlink()
        self.assertEqual(self.client.get("/health", headers=old).status_code, 401)

    def test_the_real_bridge_is_never_served_without_tokens(self):
        with self.assertRaises(SystemExit):
            build("bridge", None)
