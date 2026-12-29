import unittest

from lights import colour, lifehue, model

from .support import by_id, home


class ColourTests(unittest.TestCase):
    def test_xy_round_trips_through_life_mcps_conversion(self):
        for hex_in in ("#FF0000", "#00FF00", "#0000FF", "#FF8800", "#FFFFFF"):
            xy = lifehue.color_to_xy(hex_in)
            self.assertEqual(colour.xy_to_hex(xy["x"], xy["y"]), hex_in)

    def test_warm_white_is_orange_and_cool_white_is_blue(self):
        warm, cool = colour.kelvin_to_hex(2200), colour.kelvin_to_hex(6500)
        self.assertGreater(int(warm[1:3], 16), int(warm[5:7], 16) + 100)
        self.assertGreater(int(cool[5:7], 16), 240)

    def test_showing_prefers_a_valid_white_temperature(self):
        light = {"color": {"xy": {"x": 0.64, "y": 0.33}}, "color_temperature": {"mirek": 250, "mirek_valid": True}}
        self.assertEqual(colour.showing(light)[1], 4000)
        light["color_temperature"] = {"mirek": None, "mirek_valid": False}
        self.assertEqual(colour.showing(light), ("#FF0000", None))
        self.assertEqual(colour.showing({}), (colour.DIM_ONLY_HEX, None))


class HomeViewTests(unittest.IsolatedAsyncioTestCase):
    async def test_rooms_come_before_zones_with_their_lights_and_colours(self):
        _, lights = await home()
        view = lights.home_view()
        self.assertEqual([g["kind"] for g in view["groups"]], ["room"] * 5 + ["zone"] * 2)
        living = by_id(view["groups"], "living")
        self.assertEqual((living["on"], living["brightness"], living["lightsOn"]), (True, 65, 3))
        self.assertEqual(len(living["lightIds"]), 4)
        self.assertEqual(len(living["colors"]), 3)
        self.assertEqual(by_id(view["groups"], "hallway")["canColor"], False)
        self.assertEqual(by_id(view["groups"], "hallway")["canTemperature"], False)

    async def test_a_light_says_what_it_can_do(self):
        _, lights = await home()
        view = {l["id"]: l for l in lights.home_view()["lights"]}
        self.assertEqual(view["l-ceiling"]["kelvin"], 2700)
        self.assertEqual((view["l-ceiling"]["canColor"], view["l-ceiling"]["canTemperature"]), (False, True))
        self.assertEqual((view["l-hall"]["canColor"], view["l-hall"]["canTemperature"]), (False, False))
        self.assertEqual(view["l-floor"]["roomId"], "living")
        self.assertEqual((view["l-ceiling"]["kelvinMin"], view["l-ceiling"]["kelvinMax"]), (2000, 6500))

    async def test_automations_are_described_and_only_known_kinds_can_be_edited(self):
        _, lights = await home()
        autos = {a["id"]: a for a in lights.home_view()["automations"]}
        morning = autos["a-morning"]
        self.assertEqual((morning["kind"], morning["groupId"], morning["sceneId"]), ("schedule", "living", "s-read"))
        self.assertEqual(morning["at"], {"type": "time", "hour": 7, "minute": 0})
        self.assertEqual((morning["fadeMinutes"], morning["days"]), (10, lifehue.DAYS[:5]))
        self.assertEqual(autos["a-evening"]["at"]["type"], "sunset")
        self.assertEqual(
            (autos["a-wake"]["kind"], autos["a-wake"]["fadeMinutes"], autos["a-wake"]["endBrightness"]),
            ("wake_up", 30, 100),
        )
        self.assertTrue(autos["a-wind-down"]["turnsOff"])
        self.assertEqual((autos["a-kitchen-timer"]["minutes"], autos["a-kitchen-timer"]["turnsOff"]), (12, True))
        self.assertEqual((autos["a-coming-home"]["kind"], autos["a-coming-home"]["editable"]), ("other", False))
        self.assertEqual(morning["summary"], "Living room → Read at 07:00 on weekdays")

    async def test_scene_detail_lists_each_lights_setting(self):
        _, lights = await home()
        detail = lights.scene_detail("s-read")
        self.assertEqual(by_id(detail["lights"], "l-shelf")["on"], False)
        reading = by_id(detail["lights"], "l-reading")
        self.assertEqual((reading["on"], reading["brightness"], reading["kelvin"]), (True, 100, 3550))

    def test_only_scene_status_and_light_state_are_not_structural(self):
        self.assertFalse(model.is_structural("update", {"type": "light", "id": "x", "on": {"on": True}}))
        self.assertTrue(model.is_structural("update", {"type": "light", "id": "x", "metadata": {"name": "n"}}))
        self.assertFalse(model.is_structural("update", {"type": "scene", "id": "x", "status": {"active": "static"}}))
        self.assertTrue(model.is_structural("update", {"type": "scene", "id": "x", "actions": []}))
        self.assertTrue(model.is_structural("add", {"type": "scene", "id": "x"}))
        self.assertTrue(model.is_structural("update", {"type": "behavior_instance", "id": "x", "enabled": False}))
        self.assertFalse(model.is_structural("update", {"type": "motion", "id": "x"}))
