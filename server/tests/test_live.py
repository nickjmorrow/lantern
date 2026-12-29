import asyncio
import json
import unittest

import httpx
from lights.api import event_stream
from lights.events import bridge_events, parse_sse
from lights.lifehue import HueError

from .support import by_id, home


async def _until(check, seconds=2.0):
    for _ in range(int(seconds / 0.01)):
        if check():
            return
        await asyncio.sleep(0.01)
    raise AssertionError("never happened")


def _event(text: str) -> tuple[str, dict]:
    name, data = text.strip().split("\n", 1)
    return name.removeprefix("event: "), json.loads(data.removeprefix("data: "))


class EventTests(unittest.IsolatedAsyncioTestCase):
    async def test_an_update_patches_the_copy_without_losing_the_rest(self):
        _, lights = await home()
        before = lights.revision, lights.structure
        stale = lights.apply_events(
            [
                {
                    "type": "update",
                    "data": [
                        {"id": "l-ceiling", "type": "light", "color_temperature": {"mirek": 250, "mirek_valid": True}}
                    ],
                }
            ]
        )
        self.assertFalse(stale)
        self.assertEqual((lights.revision, lights.structure), (before[0] + 1, before[1]))
        ceiling = by_id(lights.state_view()["lights"], "l-ceiling")
        self.assertEqual((ceiling["kelvin"], ceiling["kelvinMin"]), (4000, 2000))  # the range survived the patch

    async def test_add_and_delete_are_structural_and_an_unknown_id_asks_for_a_full_read(self):
        _, lights = await home()
        structure = lights.structure
        lights.apply_events([{"type": "delete", "data": [{"id": "s-tide", "type": "scene"}]}])
        self.assertEqual(lights.structure, structure + 1)
        self.assertNotIn("s-tide", [s["id"] for s in lights.home_view()["scenes"]])
        self.assertTrue(
            lights.apply_events(
                [{"type": "update", "data": [{"id": "never-seen", "type": "light", "on": {"on": True}}]}]
            )
        )
        revision = lights.revision
        self.assertFalse(lights.apply_events([{"type": "error", "data": []}, {"type": "update", "data": [{}]}]))
        self.assertEqual(lights.revision, revision)

    async def test_a_change_made_elsewhere_reaches_the_service(self):
        fake, lights = await home()
        task = asyncio.create_task(lights.follow(fake.events))
        try:
            await _until(lambda: lights.online)
            other_app = fake.bridge()  # the Hue app, a wall switch, Claude: anything but this service
            await other_app.put("light", "l-hall", {"on": {"on": True}, "dimming": {"brightness": 12.0}})
            await _until(lambda: by_id(lights.state_view()["lights"], "l-hall")["on"])
            hallway = by_id(lights.state_view()["groups"], "hallway")
            self.assertEqual((hallway["on"], hallway["brightness"]), (True, 12))
            new_id = await other_app.post(
                "scene",
                {
                    "type": "scene",
                    "metadata": {"name": "Made elsewhere"},
                    "group": {"rid": "hallway", "rtype": "room"},
                    "actions": [],
                },
            )
            await _until(lambda: any(s["id"] == new_id for s in lights.home_view()["scenes"]))
        finally:
            task.cancel()

    async def test_the_apps_are_told_when_the_bridge_goes_away_and_comes_back(self):
        fake, lights = await home()
        import lights.service as service

        service.RETRY_FIRST_S, first = 0.01, service.RETRY_FIRST_S
        self.addCleanup(setattr, service, "RETRY_FIRST_S", first)
        task = asyncio.create_task(lights.follow(fake.events))
        try:
            await _until(lambda: lights.online)
            fake.unreachable = True
            fake._news.set()
            await _until(lambda: not lights.online)
            self.assertFalse(lights.state_view()["bridgeOnline"])
            fake.unreachable = False
            await _until(lambda: lights.online)
        finally:
            task.cancel()

    async def test_wait_returns_at_once_when_behind_and_times_out_when_current(self):
        _, lights = await home()
        self.assertTrue(await lights.wait(lights.revision - 1, 5))
        self.assertFalse(await lights.wait(lights.revision, 0.01))
        waiter = asyncio.create_task(lights.wait(lights.revision, 5))
        await asyncio.sleep(0)
        lights.apply_events([{"type": "update", "data": [{"id": "l-hall", "type": "light", "on": {"on": True}}]}])
        self.assertTrue(await waiter)

    async def test_an_app_hears_the_home_then_each_change(self):
        fake, lights = await home()
        stream = event_stream(lights, keepalive=0.05)
        name, body = _event(await anext(stream))
        self.assertEqual(name, "home")
        self.assertEqual(len(body["scenes"]), 13)
        self.assertEqual(await anext(stream), ": ping\n\n")
        await lights.set_group("hallway", on=True)
        lights.apply_events(fake.drain())
        name, body = _event(await anext(stream))
        self.assertEqual(name, "state")
        self.assertNotIn("scenes", body)
        self.assertTrue(by_id(body["groups"], "hallway")["on"])
        await lights.create_scene("New", "hallway")
        name, body = _event(await anext(stream))
        self.assertEqual((name, len(body["scenes"])), ("home", 14))
        await stream.aclose()


class BridgeStreamTests(unittest.IsolatedAsyncioTestCase):
    async def test_parse_sse_reads_data_and_skips_comments(self):
        async def lines():
            for line in (
                ": hi",
                "",
                "id: 1:0",
                'data: [{"type": "update", "data": []}]',
                "",
                "data: [",
                "data: ]",
                "",
                'data: {"not": "a list"}',
                "",
            ):
                yield line

        self.assertEqual([m async for m in parse_sse(lines())], [[{"type": "update", "data": []}], []])

    async def test_the_stream_is_asked_for_with_the_key(self):
        seen = {}

        def handler(request: httpx.Request) -> httpx.Response:
            seen.update(
                url=str(request.url), key=request.headers["hue-application-key"], accept=request.headers["accept"]
            )
            return httpx.Response(200, content=b': hi\n\nid: 1\ndata: [{"type":"update","data":[{"id":"a"}]}]\n\n')

        source = bridge_events("bridge.test", "the-key", transport=httpx.MockTransport(handler))
        self.assertEqual([m async for m in source()], [[{"type": "update", "data": [{"id": "a"}]}]])
        self.assertEqual(
            seen, {"url": "https://bridge.test/eventstream/clip/v2", "key": "the-key", "accept": "text/event-stream"}
        )

    async def test_a_refused_stream_is_an_error(self):
        source = bridge_events("bridge.test", "bad", transport=httpx.MockTransport(lambda _r: httpx.Response(403)))
        with self.assertRaises(HueError):
            [m async for m in source()]
