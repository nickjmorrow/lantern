import copy
import unittest

from lights.lifehue import DAYS, HueError
from lights.service import NotFound

from .support import by_id, home, settle


class LightTests(unittest.IsolatedAsyncioTestCase):
    async def test_a_room_changes_in_one_bridge_command(self):
        fake, lights = await home()
        await lights.set_group("living", brightness=30, kelvin=3000)
        self.assertEqual(
            fake.requests,
            [
                (
                    "PUT",
                    "grouped_light",
                    "g-living",
                    {"dimming": {"brightness": 30.0}, "color_temperature": {"mirek": 333}, "on": {"on": True}},
                )
            ],
        )
        await settle(fake, lights)
        living = by_id(lights.state_view()["groups"], "living")
        self.assertEqual((living["on"], living["brightness"], living["lightsOn"]), (True, 30, 4))
        self.assertEqual(living["colors"], [by_id(lights.state_view()["lights"], "l-ceiling")["hex"]])

    async def test_off_brightness_zero_and_colour(self):
        fake, lights = await home()
        await lights.set_group("studio", brightness=0)
        await lights.set_group("kitchen", on=False)
        await lights.set_group("living", color="#00ff00")
        await settle(fake, lights)
        groups = lights.state_view()["groups"]
        self.assertFalse(by_id(groups, "studio")["on"])
        self.assertFalse(by_id(groups, "kitchen")["on"])
        state = {l["id"]: l for l in lights.state_view()["lights"]}
        self.assertEqual(state["l-floor"]["hex"], "#00FF00")
        self.assertEqual(state["l-ceiling"]["kelvin"], 2700)  # a white-only bulb keeps its white

    async def test_a_light_is_refused_what_it_cannot_do(self):
        fake, lights = await home()
        with self.assertRaisesRegex(HueError, "can't show colours"):
            await lights.set_light("l-ceiling", color="#ff0000")
        with self.assertRaisesRegex(HueError, "white temperature"):
            await lights.set_light("l-hall", kelvin=3000)
        self.assertEqual(fake.requests, [])
        await lights.set_light("l-hall", on=True, brightness=40)
        await lights.set_light("l-ceiling", kelvin=2000)
        self.assertEqual(fake.requests[-1][3]["color_temperature"], {"mirek": 500})

    async def test_bad_values_and_missing_ids(self):
        _, lights = await home()
        for bad in ({"brightness": 101}, {"brightness": "50"}, {"kelvin": 1000}, {"on": "yes"}, {"color": "#zzz"}, {}):
            with self.assertRaises(HueError, msg=bad):
                await lights.set_group("living", **bad)
        with self.assertRaises(NotFound):
            await lights.set_group("nowhere", on=True)
        with self.assertRaises(NotFound):
            await lights.set_light("nothing", on=True)

    async def test_all_off(self):
        fake, lights = await home()
        await lights.all_off()
        await settle(fake, lights)
        self.assertEqual(sum(l["on"] for l in lights.state_view()["lights"]), 0)
        self.assertFalse(any(g["on"] for g in lights.state_view()["groups"]))


class SceneTests(unittest.IsolatedAsyncioTestCase):
    async def test_recall_applies_the_scene_and_marks_it_on(self):
        fake, lights = await home()
        await lights.recall_scene("s-read")
        await settle(fake, lights)
        state = lights.state_view()
        self.assertEqual(state["activeSceneIds"], ["s-read"])
        on = {l["id"]: (l["on"], l["brightness"]) for l in state["lights"]}
        self.assertEqual((on["l-shelf"], on["l-reading"]), ((False, 45), (True, 100)))
        await lights.recall_scene("s-relax", brightness=20)
        await settle(fake, lights)
        self.assertEqual(lights.state_view()["activeSceneIds"], ["s-relax"])
        self.assertEqual(by_id(lights.state_view()["lights"], "l-floor")["brightness"], 20)

    async def test_changing_a_light_by_hand_ends_the_scene(self):
        fake, lights = await home()
        await lights.recall_scene("s-read")
        await lights.set_light("l-floor", brightness=10)
        await settle(fake, lights)
        self.assertEqual(lights.state_view()["activeSceneIds"], [])

    async def test_create_from_how_the_room_looks_now(self):
        fake, lights = await home()
        scene_id = await lights.create_scene(" Movie ", "living")
        post = fake.requests[0]
        self.assertEqual(
            (post[0], post[1], post[3]["metadata"], post[3]["group"]),
            ("POST", "scene", {"name": "Movie"}, {"rid": "living", "rtype": "room"}),
        )
        actions = {a["target"]["rid"]: a["action"] for a in post[3]["actions"]}
        self.assertEqual(actions["l-reading"], {"on": {"on": False}})
        self.assertEqual(
            actions["l-ceiling"],
            {"on": {"on": True}, "dimming": {"brightness": 80.0}, "color_temperature": {"mirek": 370}},
        )
        self.assertIn("color", actions["l-floor"])
        self.assertEqual(by_id(lights.home_view()["scenes"], scene_id)["name"], "Movie")

    async def test_create_as_described_leaves_unlisted_lights_off(self):
        _fake, lights = await home()
        described = [
            {"id": "l-floor", "brightness": 40, "color": "#ff0000"},
            {"id": "l-ceiling", "kelvin": 2000, "brightness": 10},
            {"id": "l-shelf", "on": False},
        ]
        scene_id = await lights.create_scene("Red", "living", described)
        detail = {l["id"]: l for l in lights.scene_detail(scene_id)["lights"]}
        self.assertEqual((detail["l-floor"]["hex"], detail["l-floor"]["brightness"]), ("#FF0000", 40))
        self.assertEqual(detail["l-ceiling"]["kelvin"], 2000)
        self.assertFalse(detail["l-shelf"]["on"])
        self.assertFalse(detail["l-reading"]["on"])

    async def test_create_is_refused_for_a_taken_name_a_bad_name_or_a_light_elsewhere(self):
        fake, lights = await home()
        with self.assertRaisesRegex(HueError, "already has a scene"):
            await lights.create_scene("relax", "living")
        with self.assertRaisesRegex(HueError, "1 to 32"):
            await lights.create_scene("x" * 33, "living")
        with self.assertRaisesRegex(HueError, "own room"):
            await lights.create_scene("Mixed", "living", [{"id": "l-counter"}])
        with self.assertRaisesRegex(HueError, "not both"):
            await lights.create_scene("Both", "living", [{"id": "l-floor", "color": "#ff0000", "kelvin": 3000}])
        self.assertEqual(fake.requests, [])
        await lights.create_scene("Relax", "studio")  # the same name in another room is fine

    async def test_rename_resave_and_delete(self):
        fake, lights = await home()
        await lights.update_scene("s-ember", name="Hearth")
        self.assertEqual(by_id(lights.home_view()["scenes"], "s-ember")["name"], "Hearth")
        await lights.set_group("living", on=False)
        await settle(fake, lights)
        await lights.update_scene("s-ember", save_current=True)
        self.assertFalse(any(l["on"] for l in lights.scene_detail("s-ember")["lights"]))
        await lights.update_scene("s-ember", lights=[{"id": "l-floor", "brightness": 5}])
        self.assertEqual(by_id(lights.scene_detail("s-ember")["lights"], "l-floor")["brightness"], 5)
        with self.assertRaisesRegex(HueError, "Nothing to change"):
            await lights.update_scene("s-ember")

    async def test_editing_a_scene_leaves_the_lights_it_does_not_name_alone(self):
        fake, lights = await home()
        scene = fake.resources["s-ember"]
        # As the Hue app can leave it: one light with an effect, and one of the room's lights not in the scene.
        scene["actions"] = [a for a in scene["actions"] if a["target"]["rid"] != "l-reading"]
        kept = next(a for a in scene["actions"] if a["target"]["rid"] == "l-ceiling")
        kept["action"]["effects"] = {"effect": "candle"}
        before = copy.deepcopy(kept)
        await lights.refresh()
        await lights.update_scene("s-ember", name="Hearth", lights=[{"id": "l-floor", "on": True, "brightness": 5}])
        after = {a["target"]["rid"]: a for a in fake.resources["s-ember"]["actions"]}
        self.assertEqual(after["l-ceiling"], before)
        self.assertNotIn("l-reading", after)
        self.assertEqual(after["l-floor"]["action"]["dimming"], {"brightness": 5.0})
        await lights.update_scene("s-ember", lights=[{"id": "l-reading", "on": False}])
        self.assertIn("l-reading", {a["target"]["rid"] for a in fake.resources["s-ember"]["actions"]})
        await lights.delete_scene("s-ember")
        with self.assertRaises(NotFound):
            lights.scene_detail("s-ember")


class AutomationTests(unittest.IsolatedAsyncioTestCase):
    async def test_each_kind_is_created_in_the_bridges_own_format(self):
        fake, lights = await home()
        where = [{"group": {"rid": "living", "rtype": "room"}}]
        seven = {"type": "time", "hour": 7, "minute": 30}
        await lights.create_automation(
            "schedule", "Dusk", "living", at={"type": "sunset"}, days=DAYS, scene_id="s-relax", fade_minutes=5
        )
        await lights.create_automation("schedule", "Lights out", "living", at=seven, days=["sunday", "saturday"])
        await lights.create_automation("wake_up", "Rise", "living", at=seven, days=DAYS[:5], end_brightness=80)
        await lights.create_automation("go_to_sleep", "Settle", "living", at=seven, days=DAYS, fade_minutes=15)
        await lights.create_automation("timer", "Tea", "living", minutes=4)
        posts = {r[3]["metadata"]["name"]: r[3] for r in fake.requests if r[0] == "POST"}
        self.assertEqual(
            {p["script_id"] for p in posts.values()}, {"script-schedule", "script-wake", "script-sleep", "script-timer"}
        )
        self.assertTrue(all(p["enabled"] and p["type"] == "behavior_instance" for p in posts.values()))
        self.assertEqual(
            posts["Dusk"]["configuration"],
            {
                "what": [{"group": {"rid": "living", "rtype": "room"}, "recall": {"rid": "s-relax", "rtype": "scene"}}],
                "when_extended": {
                    "recurrence_days": DAYS,
                    "start_at": {"time_point": {"type": "sunset"}, "transition": {"minutes": 5}},
                },
                "where": where,
            },
        )
        out = posts["Lights out"]["configuration"]
        self.assertEqual(out["what"][0]["recall"], {"rid": "recipe-lights-off", "rtype": "recipe"})
        self.assertEqual(
            out["when_extended"],
            {
                "recurrence_days": ["saturday", "sunday"],
                "start_at": {"time_point": {"type": "time", "time": {"hour": 7, "minute": 30}}},
            },
        )
        self.assertEqual(
            posts["Rise"]["configuration"],
            {
                "end_brightness": 80.0,
                "fade_in_duration": {"seconds": 1800},
                "style": "sunrise",
                "when": {
                    "recurrence_days": DAYS[:5],
                    "time_point": {"type": "time", "time": {"hour": 7, "minute": 30}},
                },
                "where": where,
            },
        )
        self.assertEqual(posts["Settle"]["configuration"]["fade_out_duration"], {"seconds": 900})
        self.assertEqual(posts["Settle"]["configuration"]["end_state"], "turn_off")
        self.assertEqual(
            posts["Tea"]["configuration"],
            {
                "duration": {"seconds": 240},
                "what": [
                    {
                        "group": {"rid": "living", "rtype": "room"},
                        "recall": {"rid": "recipe-lights-off", "rtype": "recipe"},
                    }
                ],
                "where": where,
            },
        )
        self.assertEqual(len(lights.home_view()["automations"]), 12)

    async def test_create_is_refused_for_bad_input(self):
        fake, lights = await home()
        ok = {"at": {"type": "time", "hour": 7, "minute": 0}, "days": ["monday"]}
        cases = [
            (("alarm", "X", "living"), ok),
            (("schedule", "Morning", "living"), ok),  # the name is taken
            (("schedule", "", "living"), ok),
            (("schedule", "X", "living"), {**ok, "days": []}),
            (("schedule", "X", "living"), {**ok, "days": ["funday"]}),
            (("schedule", "X", "living"), {**ok, "at": {"type": "time", "hour": 24, "minute": 0}}),
            (("schedule", "X", "living"), {**ok, "at": {"type": "noon"}}),
            (("schedule", "X", "living"), {**ok, "scene_id": "s-bright"}),  # another room's scene
            (("schedule", "X", "living"), {**ok, "fade_minutes": 61}),
            (("wake_up", "X", "living"), {**ok, "end_brightness": 0}),
            (("timer", "X", "living"), {"minutes": 0}),
            (("timer", "X", "living"), {}),
        ]
        for args, kwargs in cases:
            with self.assertRaises(HueError, msg=(args, kwargs)):
                await lights.create_automation(*args, **kwargs)
        with self.assertRaises(NotFound):
            await lights.create_automation("timer", "X", "nowhere", minutes=5)
        self.assertEqual(fake.requests, [])

    async def test_edit_each_field(self):
        _fake, lights = await home()
        await lights.update_automation(
            "a-morning",
            name="Early",
            at={"type": "time", "hour": 6, "minute": 15},
            days=["monday"],
            sceneId="s-relax",
            fadeMinutes=None,
        )
        early = by_id(lights.home_view()["automations"], "a-morning")
        self.assertEqual(
            (
                early["name"],
                early["at"]["hour"],
                early["at"]["minute"],
                early["days"],
                early["sceneId"],
                early["fadeMinutes"],
            ),
            ("Early", 6, 15, ["monday"], "s-relax", None),
        )
        await lights.update_automation("a-morning", sceneId=None)
        self.assertTrue(by_id(lights.home_view()["automations"], "a-morning")["turnsOff"])
        await lights.update_automation("a-wake", fadeMinutes=20, endBrightness=60)
        wake = by_id(lights.home_view()["automations"], "a-wake")
        self.assertEqual((wake["fadeMinutes"], wake["endBrightness"]), (20, 60))
        await lights.update_automation("a-wind-down", fadeMinutes=45, at={"type": "sunset"})
        down = by_id(lights.home_view()["automations"], "a-wind-down")
        self.assertEqual((down["fadeMinutes"], down["at"]["type"]), (45, "sunset"))
        await lights.update_automation("a-kitchen-timer", minutes=30, enabled=True)
        timer = by_id(lights.home_view()["automations"], "a-kitchen-timer")
        self.assertEqual((timer["minutes"], timer["enabled"]), (30, True))

    async def test_edits_that_do_not_fit_are_refused(self):
        fake, lights = await home()
        refused = [
            ("a-wake", {"sceneId": "s-bed-relax"}),
            ("a-wake", {"minutes": 5}),
            ("a-kitchen-timer", {"fadeMinutes": 5}),
            ("a-kitchen-timer", {"at": {"type": "sunset"}}),
            ("a-morning", {"endBrightness": 50}),
            ("a-morning", {"name": "Evening"}),
            ("a-morning", {"colour": "red"}),
            ("a-morning", {}),
            ("a-coming-home", {"days": ["monday"]}),
        ]
        for automation_id, changes in refused:
            with self.assertRaises(HueError, msg=(automation_id, changes)):
                await lights.update_automation(automation_id, **changes)
        self.assertEqual(fake.requests, [])

    async def test_any_automation_can_be_switched_off_and_deleted(self):
        fake, lights = await home()
        await lights.update_automation("a-coming-home", enabled=False)
        self.assertEqual(
            fake.requests, [("PUT", "behavior_instance", "a-coming-home", {"enabled": False}), ("GET", "", None, None)]
        )
        self.assertFalse(by_id(lights.home_view()["automations"], "a-coming-home")["enabled"])
        await lights.delete_automation("a-coming-home")
        with self.assertRaises(NotFound):
            await lights.delete_automation("a-coming-home")
