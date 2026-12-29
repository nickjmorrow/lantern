"""The home, kept current from the bridge's event stream, and every change the apps can ask for.

Reads come from a copy of the bridge's resources held in memory: one full read at start (and after any gap), then the
bridge's own events patch it. Writes go straight to the bridge by id; the events that follow update the copy.
"""

import asyncio
import copy
import sys
import time
from collections.abc import AsyncIterator, Callable

import httpx

from . import model, order
from .lifehue import (
    DAYS,
    SCRIPTS,
    Bridge,
    Group,
    HueError,
    build_home,
    clamp_mirek,
    color_to_xy,
    go_to_sleep_config,
    light_body,
    schedule_config,
    snapshot_action,
    timer_config,
    wake_up_config,
)

EventSource = Callable[[], AsyncIterator[list[dict]]]

RETRY_FIRST_S, RETRY_MAX_S = 1, 30
NAME_MAX = 32
SCHEDULED_KINDS = ("schedule", "wake_up", "go_to_sleep")
KINDS = (*SCHEDULED_KINDS, "timer")


class NotFound(HueError):
    """The id isn't in the home (any more)."""


def log(kind: str, **fields) -> None:
    """One line per event: a timestamp, what kind, ids and counts. Never names or anything typed."""
    detail = " ".join(f"{k}={v}" for k, v in fields.items())
    sys.stderr.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S%z')} {kind} {detail}\n")


def _name(value, what: str) -> str:
    if not isinstance(value, str) or not 1 <= len(value.strip()) <= NAME_MAX:
        raise HueError(f"{what} names are 1 to {NAME_MAX} characters.")
    return value.strip()


def _whole(value, what: str, low: int, high: int) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or not low <= value <= high:
        raise HueError(f"{what} is a whole number from {low} to {high}.")
    return value


def _time_point(at) -> dict:
    if not isinstance(at, dict):
        raise HueError("A time is {type: time, hour, minute}, or {type: sunset} or {type: sunrise}.")
    if at.get("type") in ("sunset", "sunrise"):
        return {"type": at["type"]}
    if at.get("type") != "time":
        raise HueError("A time's type is time, sunset or sunrise.")
    hour, minute = _whole(at.get("hour"), "The hour", 0, 23), _whole(at.get("minute"), "The minute", 0, 59)
    return {"type": "time", "time": {"hour": hour, "minute": minute}}


def _days(days) -> list[str]:
    if not isinstance(days, list) or not days or any(d not in DAYS for d in days):
        raise HueError("Days are a list of one or more of: " + ", ".join(DAYS) + ".")
    return sorted(set(days), key=DAYS.index)


class Lights:
    def __init__(self, bridge: Bridge, order_store: order.OrderStore | None = None):
        self.bridge = bridge
        self.order = order_store or order.OrderStore()
        if self.order.problem:
            log("order-unreadable", error=self.order.problem)
        self.resources: dict[str, dict] = {}
        self.home = build_home([])
        self.revision = 0  # goes up on every change
        self.structure = 0  # goes up when scenes, automations or the room list change
        self.online = False
        self._tick = asyncio.Event()

    # ── Keeping current ──────────────────────────────────────────────────

    def _changed(self, structural: bool) -> None:
        self.home = build_home(list(self.resources.values()))
        self.revision += 1
        if structural:
            self.structure += 1
        tick, self._tick = self._tick, asyncio.Event()
        tick.set()

    async def refresh(self) -> None:
        """Read everything from the bridge again."""
        self.resources = {r["id"]: r for r in await self.bridge.get("")}
        self.online = True
        self._changed(structural=True)

    def apply_events(self, messages: list[dict]) -> bool:
        """Patch the copy with a batch from the bridge's event stream. Returns True when the batch names something
        the copy doesn't hold, so the caller should read everything again."""
        structural = stale = touched = False
        for message in messages:
            kind = message.get("type")
            for resource in message.get("data", []):
                rid = resource.get("id")
                if not rid or kind not in ("update", "add", "delete"):
                    continue
                touched = True
                structural |= model.is_structural(kind, resource)
                if kind == "delete":
                    self.resources.pop(rid, None)
                elif kind == "add":
                    self.resources[rid] = resource
                elif rid in self.resources:
                    held = self.resources[rid]
                    for key, value in resource.items():
                        merged = isinstance(value, dict) and isinstance(held.get(key), dict)
                        held[key] = {**held[key], **value} if merged else value
                else:
                    stale = True
        if touched:
            self._changed(structural)
        return stale

    async def wait(self, revision: int, timeout: float) -> bool:
        """Until the home is past `revision`, or the timeout. True when it changed."""
        tick = self._tick
        if self.revision != revision:
            return True
        try:
            await asyncio.wait_for(tick.wait(), timeout)
        except TimeoutError:
            return False
        return True

    async def follow(self, source: EventSource) -> None:
        """Runs for the life of the service: read everything, then apply the bridge's events as they come. When the
        bridge can't be reached the apps are told (bridgeOnline false) and this tries again, backing off to 30 s."""
        delay = RETRY_FIRST_S
        while True:
            try:
                await self.refresh()
                async for messages in source():
                    delay = RETRY_FIRST_S
                    if self.apply_events(messages):
                        await self.refresh()
                log("bridge-events-ended")
            except (HueError, httpx.HTTPError, ValueError, KeyError) as e:
                log("bridge-unreachable", error=type(e).__name__, retry_s=delay)
            if self.online:
                self.online = False
                self._changed(structural=False)
            await asyncio.sleep(delay)
            delay = min(delay * 2, RETRY_MAX_S)

    def home_view(self) -> dict:
        return model.home_view(self.home, self.revision, self.online, self.order.lists)

    def state_view(self) -> dict:
        return model.state_view(self.home, self.revision, self.online, self.order.lists)

    # ── His order ────────────────────────────────────────────────────────

    def set_order(self, name, ids) -> None:
        """Keep the order of one list (order.parse says which lists there are) and tell every app."""
        _kind, group_id = order.parse(name)
        if group_id is not None:
            self._group(group_id)
        try:
            self.order.set(name, order.clean(ids))
        except order.OrderNotSaved as e:
            log("order-not-saved", error=str(e))
            raise HueError("The order couldn't be saved on the server.") from e
        self._changed(structural=True)

    # ── Finding things ───────────────────────────────────────────────────

    def _group(self, group_id) -> Group:
        group = self.home.groups.get(group_id)
        if group is None:
            raise NotFound("That room or zone isn't on the bridge any more.")
        return group

    def _scene(self, scene_id) -> dict:
        scene = self.home.scenes.get(scene_id)
        if scene is None:
            raise NotFound("That scene isn't on the bridge any more.")
        return scene

    def _automation(self, automation_id) -> dict:
        inst = self.home.automations.get(automation_id)
        if inst is None:
            raise NotFound("That automation isn't on the bridge any more.")
        return inst

    # ── Lights ───────────────────────────────────────────────────────────

    @staticmethod
    def _body(on, brightness, color, kelvin) -> dict:
        if on is not None and not isinstance(on, bool):
            raise HueError("on is true or false.")
        if brightness is not None:
            _whole(brightness, "Brightness", 0, 100)
        if kelvin is not None:
            _whole(kelvin, "White temperature (kelvin)", model.KELVIN_MIN, model.KELVIN_MAX)
        if color is not None and not isinstance(color, str):
            raise HueError("A colour is a hex code like #ff8800.")
        return light_body(on, brightness, str(kelvin) if kelvin else None, color)

    async def set_group(self, group_id, on=None, brightness=None, color=None, kelvin=None) -> None:
        """A whole room or zone in one bridge command; bulbs that can't do the colour keep theirs."""
        group = self._group(group_id)
        if not group.grouped_light:
            raise HueError(f"{group.name} has no lights.")
        await self.bridge.put("grouped_light", group.grouped_light, self._body(on, brightness, color, kelvin))

    async def set_light(self, light_id, on=None, brightness=None, color=None, kelvin=None) -> None:
        light = self.home.lights.get(light_id)
        if light is None:
            raise NotFound("That light isn't on the bridge any more.")
        body = self._body(on, brightness, color, kelvin)
        if "color" in body and "color" not in light:
            raise HueError("That light can't show colours.")
        if "color_temperature" in body:
            if "color_temperature" not in light:
                raise HueError("That light can't change its white temperature.")
            body["color_temperature"] = {"mirek": clamp_mirek(body["color_temperature"]["mirek"], light)}
        await self.bridge.put("light", light_id, body)

    async def all_off(self) -> None:
        if not self.home.everything:
            raise HueError("The Hue Bridge has no all-lights group.")
        await self.bridge.put("grouped_light", self.home.everything, {"on": {"on": False}})

    # ── Scenes ───────────────────────────────────────────────────────────

    def scene_detail(self, scene_id) -> dict:
        return model.scene_detail(self._scene(scene_id))

    def _actions(self, group: Group, settings) -> list[dict]:
        """Scene actions for every light in the group: as they are now (settings None), or as described. A light
        the description leaves out is off in the scene."""
        if settings is not None and not isinstance(settings, list):
            raise HueError("lights is a list of {id, on, brightness, color or kelvin}.")
        described = {}
        for s in settings or []:
            if not isinstance(s, dict) or s.get("id") not in group.lights:
                raise HueError("A scene can only set lights in its own room or zone.")
            described[s["id"]] = s
        actions = []
        for light_id in group.lights:
            light = self.home.lights.get(light_id)
            if light is None:
                continue
            action = snapshot_action(light) if settings is None else self._action(light, described.get(light_id))
            actions.append({"target": {"rid": light_id, "rtype": "light"}, "action": action})
        return actions

    def _changed_actions(self, scene: dict, settings) -> list[dict]:
        """A scene's actions with only the described lights set anew. Every other light keeps its action exactly as
        the bridge holds it, whatever is in it (an effect, a gradient, things this app doesn't draw), and a light
        the scene doesn't have is not added unless it is described."""
        group = self._group(scene["group"]["rid"])
        if not isinstance(settings, list):
            raise HueError("lights is a list of {id, on, brightness, color or kelvin}.")
        actions = copy.deepcopy(scene.get("actions", []))
        place = {a["target"]["rid"]: index for index, a in enumerate(actions)}
        for s in settings:
            if not isinstance(s, dict) or s.get("id") not in group.lights or s["id"] not in self.home.lights:
                raise HueError("A scene can only set lights in its own room or zone.")
            entry = {"target": {"rid": s["id"], "rtype": "light"}, "action": self._action(self.home.lights[s["id"]], s)}
            if s["id"] in place:
                actions[place[s["id"]]] = entry
            else:
                actions.append(entry)
        return actions

    @staticmethod
    def _action(light: dict, setting: dict | None) -> dict:
        if setting is None or setting.get("on") is False:
            return {"on": {"on": False}}
        color, kelvin, brightness = setting.get("color"), setting.get("kelvin"), setting.get("brightness")
        if color and kelvin:
            raise HueError("Give a light a colour or a white temperature, not both.")
        action: dict = {"on": {"on": True}}
        if brightness is not None:
            action["dimming"] = {"brightness": float(_whole(brightness, "Brightness", 1, 100))}
        if color and "color" in light:
            action["color"] = {"xy": color_to_xy(color)}
        if kelvin and "color_temperature" in light:
            _whole(kelvin, "White temperature (kelvin)", model.KELVIN_MIN, model.KELVIN_MAX)
            action["color_temperature"] = {"mirek": clamp_mirek(round(1_000_000 / kelvin), light)}
        return action

    async def create_scene(self, name, group_id, lights=None) -> str:
        name, group = _name(name, "Scene"), self._group(group_id)
        taken = {
            s["metadata"]["name"].strip().lower() for s in self.home.scenes.values() if s["group"]["rid"] == group.id
        }
        if name.lower() in taken:
            raise HueError(f"{group.name} already has a scene called '{name}'.")
        scene_id = await self.bridge.post(
            "scene",
            {
                "type": "scene",
                "metadata": {"name": name},
                "group": {"rid": group.id, "rtype": group.kind},
                "actions": self._actions(group, lights),
            },
        )
        await self.refresh()
        return scene_id

    async def update_scene(self, scene_id, name=None, lights=None, save_current=False) -> None:
        scene = self._scene(scene_id)
        if lights is not None and save_current:
            raise HueError("Give lights or saveCurrent, not both.")
        body: dict = {}
        if name is not None:
            body["metadata"] = {"name": _name(name, "Scene")}
        if save_current:
            body["actions"] = self._actions(self._group(scene["group"]["rid"]), None)
        elif lights is not None:
            body["actions"] = self._changed_actions(scene, lights)
        if not body:
            raise HueError("Nothing to change. Give name, lights or saveCurrent.")
        await self.bridge.put("scene", scene_id, body)
        await self.refresh()

    async def delete_scene(self, scene_id) -> None:
        self._scene(scene_id)
        await self.bridge.delete("scene", scene_id)
        await self.refresh()

    async def recall_scene(self, scene_id, brightness=None) -> None:
        self._scene(scene_id)
        recall: dict = {"action": "active"}
        if brightness is not None:
            recall["dimming"] = {"brightness": float(_whole(brightness, "Brightness", 1, 100))}
        await self.bridge.put("scene", scene_id, {"recall": recall})

    # ── Automations ──────────────────────────────────────────────────────

    def _script_id(self, kind: str) -> str:
        wanted = SCRIPTS[kind]
        for script_id, script in self.home.scripts.items():
            if script["metadata"]["name"] == wanted:
                return script_id
        raise HueError(f"The Hue Bridge has no '{wanted}' automation type.")

    def _recall(self, group: Group, scene_id) -> dict:
        """What an automation switches a room to: one of its scenes, or off (scene_id None). Off is the bridge's own
        'lights off' recipe, found from an automation that already uses it, as life-mcp does."""
        if scene_id is not None:
            if self._scene(scene_id)["group"]["rid"] != group.id:
                raise HueError(f"That scene isn't one of {group.name}'s.")
            return {"rid": scene_id, "rtype": "scene"}
        for inst in self.home.automations.values():
            for what in inst.get("configuration", {}).get("what", []):
                if what.get("recall", {}).get("rtype") == "recipe":
                    return {"rid": what["recall"]["rid"], "rtype": "recipe"}
        raise HueError(
            "Can't find the bridge's 'lights off' recipe. Make one 'turn off' automation in the Hue app first."
        )

    def _name_free(self, name: str, but: str | None = None) -> None:
        for automation_id, inst in self.home.automations.items():
            if automation_id != but and inst["metadata"]["name"].strip().lower() == name.lower():
                raise HueError(f"There's already an automation called '{name}'.")

    async def create_automation(
        self,
        kind,
        name,
        group_id,
        at=None,
        days=None,
        fade_minutes=None,
        scene_id=None,
        end_brightness=None,
        minutes=None,
    ) -> str:
        if kind not in KINDS:
            raise HueError("kind is one of: " + ", ".join(KINDS) + ".")
        name, group = _name(name, "Automation"), self._group(group_id)
        self._name_free(name)
        if kind == "timer":
            cfg = timer_config(group, _whole(minutes, "A timer's minutes", 1, 1440), self._recall(group, scene_id))
        else:
            point, on_days = _time_point(at), _days(days)
            fade = None if fade_minutes is None else _whole(fade_minutes, "The fade (minutes)", 1, 60)
            if kind == "schedule":
                cfg = schedule_config(group, self._recall(group, scene_id), point, on_days, fade)
            elif kind == "wake_up":
                end = 100 if end_brightness is None else _whole(end_brightness, "The end brightness", 1, 100)
                cfg = wake_up_config(group, point, on_days, fade or 30, end)
            else:
                cfg = go_to_sleep_config(group, point, on_days, fade or 30)
        automation_id = await self.bridge.post(
            "behavior_instance",
            {
                "type": "behavior_instance",
                "script_id": self._script_id(kind),
                "enabled": True,
                "metadata": {"name": name},
                "configuration": cfg,
            },
        )
        await self.refresh()
        return automation_id

    async def update_automation(self, automation_id, **changes) -> None:
        """Changes any of: enabled, name, at, days, fadeMinutes, sceneId (None = off), endBrightness, minutes.
        Switching on and off works for every automation; the rest only for the kinds this app makes."""
        inst = self._automation(automation_id)
        view = model.automation_view(self.home, inst)
        body: dict = {}
        if "enabled" in changes:
            if not isinstance(changes["enabled"], bool):
                raise HueError("enabled is true or false.")
            body["enabled"] = changes["enabled"]
        if "name" in changes:
            name = _name(changes["name"], "Automation")
            self._name_free(name, but=automation_id)
            body["metadata"] = {"name": name}
        edits = {k: v for k, v in changes.items() if k not in ("enabled", "name")}
        if edits:
            if not view["editable"]:
                raise HueError(
                    f"'{view['name']}' is a kind this app can only switch on and off. Change it in the Hue app."
                )
            body["configuration"] = self._edited(inst, view, edits)
        if not body:
            raise HueError("Nothing to change.")
        await self.bridge.put("behavior_instance", automation_id, body)
        await self.refresh()

    def _edited(self, inst: dict, view: dict, edits: dict) -> dict:
        cfg = copy.deepcopy(inst.get("configuration", {}))
        kind = view["kind"]
        when = cfg.get("when_extended") or cfg.get("when")
        if ("at" in edits or "days" in edits) and when is None:
            raise HueError(f"'{view['name']}' doesn't run at a set time.")
        if "at" in edits:
            point = _time_point(edits["at"])
            if "when_extended" in cfg:
                cfg["when_extended"].setdefault("start_at", {})["time_point"] = point
            else:
                cfg["when"]["time_point"] = point
        if "days" in edits:
            when["recurrence_days"] = _days(edits["days"])
        if "sceneId" in edits:
            if not cfg.get("what"):
                raise HueError(f"'{view['name']}' has no scene to change.")
            group = self._group(view["groupId"])
            for what in cfg["what"]:
                what["recall"] = self._recall(group, edits["sceneId"])
        if "fadeMinutes" in edits:
            fade = edits["fadeMinutes"]
            if kind == "schedule":
                start = cfg["when_extended"].setdefault("start_at", {})
                if fade is None:
                    start.pop("transition", None)
                else:
                    start["transition"] = {"minutes": _whole(fade, "The fade (minutes)", 1, 60)}
            elif kind in ("wake_up", "go_to_sleep"):
                key = "fade_in_duration" if kind == "wake_up" else "fade_out_duration"
                cfg[key] = {"seconds": _whole(fade, "The fade (minutes)", 1, 60) * 60}
            else:
                raise HueError("A timer has no fade.")
        if "endBrightness" in edits:
            if kind != "wake_up":
                raise HueError("Only a wake-up has an end brightness.")
            cfg["end_brightness"] = float(_whole(edits["endBrightness"], "The end brightness", 1, 100))
        if "minutes" in edits:
            if kind != "timer":
                raise HueError("Only a timer runs for a number of minutes.")
            cfg["duration"] = {"seconds": _whole(edits["minutes"], "A timer's minutes", 1, 1440) * 60}
        unknown = set(edits) - {"at", "days", "sceneId", "fadeMinutes", "endBrightness", "minutes"}
        if unknown:
            raise HueError("Unknown field: " + ", ".join(sorted(unknown)) + ".")
        return cfg

    async def delete_automation(self, automation_id) -> None:
        self._automation(automation_id)
        await self.bridge.delete("behavior_instance", automation_id)
        await self.refresh()
