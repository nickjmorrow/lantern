"""A Hue Bridge that isn't there: CLIP v2-shaped resources in memory, behind httpx.MockTransport.

It behaves enough like the real one for the tests and for the apps on sample data: a light or room command changes
the lights, a scene recall applies its actions, creates and deletes stick, and every change comes back out as the
events the real bridge would stream.
"""

import asyncio
import copy
import json
import uuid

import httpx

from .lifehue import Bridge

OFF_RECIPE = "recipe-lights-off"
STATE_KEYS = ("on", "dimming", "color", "color_temperature", "gradient")


def light(id, device, name, on=True, brightness=50.0, xy=None, mirek=None, color=False, ct=False):
    r = {
        "id": id,
        "type": "light",
        "owner": {"rid": device, "rtype": "device"},
        "metadata": {"name": name},
        "on": {"on": on},
        "dimming": {"brightness": brightness},
    }
    if ct or color:
        r["color_temperature"] = {
            "mirek": mirek,
            "mirek_valid": mirek is not None,
            "mirek_schema": {"mirek_minimum": 153, "mirek_maximum": 500},
        }
    if color:
        r["color"] = {"xy": xy or {"x": 0.45, "y": 0.41}}
    return r


def device(id, name, light_id):
    return {
        "id": id,
        "type": "device",
        "metadata": {"name": name, "archetype": "classic_bulb"},
        "services": [{"rid": light_id, "rtype": "light"}],
    }


def group(id, kind, name, children, grouped_light, archetype="other"):
    return {
        "id": id,
        "type": kind,
        "metadata": {"name": name, "archetype": archetype},
        "children": children,
        "services": [{"rid": grouped_light, "rtype": "grouped_light"}],
    }


def grouped(id, owner, rtype):
    return {"id": id, "type": "grouped_light", "owner": {"rid": owner, "rtype": rtype}, "on": {"on": False}}


def scene(id, name, group_id, kind, actions):
    return {
        "id": id,
        "type": "scene",
        "metadata": {"name": name},
        "group": {"rid": group_id, "rtype": kind},
        "actions": [{"target": {"rid": lid, "rtype": "light"}, "action": a} for lid, a in actions.items()],
        "status": {"active": "inactive"},
    }


def automation(id, script_id, name, configuration, enabled=True):
    return {
        "id": id,
        "type": "behavior_instance",
        "script_id": script_id,
        "enabled": enabled,
        "metadata": {"name": name},
        "configuration": configuration,
    }


def _merge(held: dict, change: dict) -> None:
    for key, value in change.items():
        if isinstance(value, dict) and isinstance(held.get(key), dict):
            held[key] = {**held[key], **value}
        else:
            held[key] = value


class FakeBridge:
    def __init__(self, resources: list[dict]):
        self.resources: dict[str, dict] = {r["id"]: copy.deepcopy(r) for r in resources}
        self.requests: list[tuple[str, str, str | None, dict | None]] = []  # (method, type, id, body)
        self.unreachable = False
        self.pending: list[dict] = []  # event messages not yet read
        self._news = asyncio.Event()
        self._regroup(emit=False)

    # ── Wiring ───────────────────────────────────────────────────────────

    def bridge(self) -> Bridge:
        return Bridge("bridge.test", "test-key", transport=httpx.MockTransport(self.handler))

    def drain(self) -> list[dict]:
        messages, self.pending = self.pending, []
        return messages

    async def events(self):
        """The event stream, as an EventSource for Lights.follow."""
        while True:
            await self._news.wait()
            self._news.clear()
            if self.unreachable:
                raise httpx.ConnectError("the fake bridge is switched off")
            yield self.drain()

    def _emit(self, kind: str, data: dict) -> None:
        self.pending.append({"type": kind, "data": [copy.deepcopy(data)]})
        self._news.set()

    def of(self, rtype: str) -> list[dict]:
        return [r for r in self.resources.values() if r["type"] == rtype]

    # ── Behaviour ────────────────────────────────────────────────────────

    def _members(self, grouped_light: dict) -> list[dict]:
        owner = self.resources.get(grouped_light["owner"]["rid"])
        if owner is None:  # the bridge_home group: every light
            return self.of("light")
        out = []
        for child in owner.get("children", []):
            if child["rtype"] == "light":
                out.append(self.resources[child["rid"]])
            else:
                out += [l for l in self.of("light") if l["owner"]["rid"] == child["rid"]]
        return out

    def _regroup(self, emit: bool = True) -> None:
        """Each grouped_light is on when any member is, at the average brightness of those that are."""
        for g in self.of("grouped_light"):
            lit = [m for m in self._members(g) if m["on"]["on"]]
            state = {"on": {"on": bool(lit)}}
            if lit:
                state["dimming"] = {"brightness": round(sum(m["dimming"]["brightness"] for m in lit) / len(lit), 2)}
            if any(g.get(k) != v for k, v in state.items()):
                _merge(g, state)
                if emit:
                    self._emit("update", {"id": g["id"], "type": "grouped_light", **state})

    def _set_light(self, target: dict, change: dict) -> None:
        change = {k: copy.deepcopy(v) for k, v in change.items() if (k in STATE_KEYS and k in target) or k == "on"}
        if "color" in change and "color_temperature" in target:
            change["color_temperature"] = {"mirek": None, "mirek_valid": False}
        elif "color_temperature" in change:
            change["color_temperature"]["mirek_valid"] = True
        if not change:
            return
        _merge(target, change)
        self._emit("update", {"id": target["id"], "type": "light", "owner": target["owner"], **change})

    def _scenes_off(self, light_ids: set[str], but: str | None = None) -> None:
        """Changing a light by hand ends whatever scene was showing on it."""
        for s in self.of("scene"):
            touched = {a["target"]["rid"] for a in s.get("actions", [])} & light_ids
            if s["id"] != but and touched and s["status"]["active"] != "inactive":
                s["status"] = {"active": "inactive"}
                self._emit("update", {"id": s["id"], "type": "scene", "status": s["status"]})

    def _put(self, rtype: str, target: dict, body: dict) -> None:
        if rtype == "light":
            self._set_light(target, body)
            self._scenes_off({target["id"]})
        elif rtype == "grouped_light":
            members = self._members(target)
            delta = body.get("dimming_delta")
            for m in members:
                change = dict(body)
                if delta:
                    step = delta["brightness_delta"] * (1 if delta["action"] == "up" else -1)
                    change["dimming"] = {"brightness": min(100.0, max(1.0, m["dimming"]["brightness"] + step))}
                self._set_light(m, change)
            self._scenes_off({m["id"] for m in members})
        elif rtype == "scene" and "recall" in body:
            brightness = body["recall"].get("dimming", {}).get("brightness")
            ids = set()
            for action in target.get("actions", []):
                change = copy.deepcopy(action["action"])
                if brightness is not None and change.get("on", {}).get("on"):
                    change["dimming"] = {"brightness": brightness}
                self._set_light(self.resources[action["target"]["rid"]], change)
                ids.add(action["target"]["rid"])
            self._scenes_off(ids, but=target["id"])
            target["status"] = {"active": "static"}
            self._emit("update", {"id": target["id"], "type": "scene", "status": target["status"]})
        else:
            change = {k: v for k, v in body.items() if k not in ("recall", "type")}
            target.update(copy.deepcopy(change))  # the bridge replaces actions and configuration whole
            self._emit("update", {"id": target["id"], "type": rtype, **change})
        self._regroup()

    def handler(self, request: httpx.Request) -> httpx.Response:
        if self.unreachable:
            raise httpx.ConnectError("the fake bridge is switched off")
        rtype, *rest = [p for p in request.url.path.split("/")[4:] if p] or [""]  # /clip/v2/resource[/<type>[/<id>]]
        rid = rest[0] if rest else None
        body = json.loads(request.content) if request.content else None
        self.requests.append((request.method, rtype, rid, body))

        def ok(data):
            return httpx.Response(200, json={"errors": [], "data": data})

        def refuse(status, text):
            return httpx.Response(status, json={"errors": [{"description": text}], "data": []})

        if request.method == "GET":
            return ok([r for r in self.resources.values() if not rtype or r["type"] == rtype])
        if request.method == "POST":
            name = (body or {}).get("metadata", {}).get("name", "")
            if not 1 <= len(name) <= 32:
                return refuse(400, "metadata.name must be 1 to 32 characters")
            if rtype == "behavior_instance" and body.get("script_id") not in self.resources:
                return refuse(400, "unknown script_id")
            new = {**body, "id": str(uuid.uuid4()), "type": rtype}
            if rtype == "scene":
                new["status"] = {"active": "inactive"}
            self.resources[new["id"]] = new
            self._emit("add", new)
            return ok([{"rid": new["id"], "rtype": rtype}])
        target = self.resources.get(rid)
        if target is None or target["type"] != rtype:
            return refuse(404, "Not Found")
        if request.method == "DELETE":
            del self.resources[rid]
            self._emit("delete", {"id": rid, "type": rtype})
            return ok([{"rid": rid, "rtype": rtype}])
        self._put(rtype, target, body or {})
        return ok([{"rid": rid, "rtype": rtype}])
