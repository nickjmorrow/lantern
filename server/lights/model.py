"""What the apps see: the home as plain JSON, built from life-mcp's Home."""

from .colour import KELVIN_MAX, KELVIN_MIN, mirek_to_kelvin, showing
from .lifehue import SCRIPTS, Home, describe_automation, light_name

MAX_SWATCHES = 5
KIND_OF_SCRIPT = {name: kind for kind, name in SCRIPTS.items()}
STATE_ONLY_SCENE_KEYS = {"id", "id_v1", "type", "owner", "status"}


def _name(home: Home, light_id: str) -> str:
    try:
        return light_name(home, light_id)
    except KeyError:  # a light whose device the bridge didn't list
        return home.lights[light_id].get("metadata", {}).get("name", "Light")


def _kelvin_range(light: dict) -> tuple[int, int] | None:
    schema = (light.get("color_temperature") or {}).get("mirek_schema")
    if not schema:
        return None
    return (
        max(KELVIN_MIN, mirek_to_kelvin(schema["mirek_maximum"])),
        min(KELVIN_MAX, mirek_to_kelvin(schema["mirek_minimum"])),
    )


def light_view(home: Home, light_id: str) -> dict:
    light = home.lights[light_id]
    device = light.get("owner", {}).get("rid")
    on = bool(light.get("on", {}).get("on"))
    colour, kelvin = showing(light)
    kelvins = _kelvin_range(light)
    return {
        "id": light_id,
        "name": _name(home, light_id),
        "roomId": home.room_of_device.get(device),
        "on": on,
        "brightness": round(light.get("dimming", {}).get("brightness", 100.0)),
        "hex": colour,
        "kelvin": kelvin,
        "canDim": "dimming" in light,
        "canColor": "color" in light,
        "canTemperature": kelvins is not None,
        "kelvinMin": kelvins[0] if kelvins else None,
        "kelvinMax": kelvins[1] if kelvins else None,
        "reachable": home.connectivity.get(device, "connected") == "connected",
    }


def _swatches(colours: list[str]) -> list[str]:
    return list(dict.fromkeys(colours))[:MAX_SWATCHES]


Order = dict[str, list[str]]
LAST = 1_000_000


def _rank(order: Order | None, name: str) -> dict[str, int]:
    return {item: place for place, item in enumerate((order or {}).get(name, []))}


def group_view(home: Home, group, lights: dict[str, dict], order: Order | None = None) -> dict:
    place = _rank(order, f"lights:{group.id}")
    # sorted() is stable: lights with no place of their own keep the bridge's order, after the placed ones.
    members = sorted((lights[i] for i in group.lights if i in lights), key=lambda m: place.get(m["id"], LAST))
    grouped = home.grouped.get(group.grouped_light, {})
    tunable = [m for m in members if m["canTemperature"]]
    return {
        "id": group.id,
        "name": group.name,
        "kind": group.kind,
        "archetype": group.archetype,
        "on": bool(grouped.get("on", {}).get("on")),
        "brightness": round(grouped.get("dimming", {}).get("brightness", 0.0)),
        "lightIds": [m["id"] for m in members],
        "lightsOn": sum(m["on"] for m in members),
        "colors": _swatches([m["hex"] for m in members if m["on"]]),
        "canColor": any(m["canColor"] for m in members),
        "canTemperature": bool(tunable),
        "kelvinMin": min((m["kelvinMin"] for m in tunable), default=None),
        "kelvinMax": max((m["kelvinMax"] for m in tunable), default=None),
    }


def scene_light(action: dict) -> dict:
    """One light's setting inside a scene, as the scene editor shows it."""
    what = action.get("action", {})
    colour, kelvin = showing(what)
    return {
        "id": action["target"]["rid"],
        "on": bool(what.get("on", {}).get("on")),
        "brightness": round(what["dimming"]["brightness"]) if "dimming" in what else None,
        "hex": colour if ("color" in what or "gradient" in what or kelvin) else None,
        "kelvin": kelvin,
    }


def scene_view(scene: dict) -> dict:
    lit = [s for s in map(scene_light, scene.get("actions", [])) if s["on"] and s["hex"]]
    return {
        "id": scene["id"],
        "name": scene["metadata"]["name"],
        "groupId": scene["group"]["rid"],
        "active": scene.get("status", {}).get("active", "inactive") != "inactive",
        "colors": _swatches([s["hex"] for s in lit]),
    }


def scene_detail(scene: dict) -> dict:
    return {**scene_view(scene), "lights": [scene_light(a) for a in scene.get("actions", [])]}


def _when(cfg: dict) -> tuple[dict | None, list[str]]:
    when = cfg.get("when_extended") or cfg.get("when") or {}
    point = when.get("start_at", {}).get("time_point") if "when_extended" in cfg else when.get("time_point")
    return point, when.get("recurrence_days", [])


def _fade_minutes(cfg: dict) -> int | None:
    minutes = cfg.get("when_extended", {}).get("start_at", {}).get("transition", {}).get("minutes")
    if minutes:
        return minutes
    for key in ("fade_in_duration", "fade_out_duration"):
        if key in cfg:
            return round(cfg[key].get("seconds", 0) / 60)
    return None


def automation_view(home: Home, inst: dict) -> dict:
    cfg = inst.get("configuration", {})
    script = home.scripts.get(inst.get("script_id"), {}).get("metadata", {}).get("name", "")
    kind = KIND_OF_SCRIPT.get(script, "other")
    groups = [w["group"]["rid"] for w in cfg.get("where", []) if "group" in w]
    recalls = [w.get("recall", {}) for w in cfg.get("what", [])]
    scene_id = next((r["rid"] for r in recalls if r.get("rtype") == "scene"), None)
    point, days = _when(cfg)
    at = None
    if point:
        clock = point.get("time", {})
        at = {"type": point.get("type", "time"), "hour": clock.get("hour", 0), "minute": clock.get("minute", 0)}
    one_group = len(groups) == 1 and groups[0] in home.groups
    return {
        "id": inst["id"],
        "name": inst["metadata"]["name"].strip(),
        "kind": kind,
        "kindName": script,
        "enabled": bool(inst.get("enabled")),
        "groupId": groups[0] if one_group else None,
        "at": at,
        "days": days,
        "fadeMinutes": _fade_minutes(cfg),
        "sceneId": scene_id,
        "turnsOff": any(r.get("rtype") == "recipe" for r in recalls) or kind == "go_to_sleep",
        "endBrightness": round(cfg["end_brightness"]) if "end_brightness" in cfg else None,
        "minutes": round(cfg["duration"]["seconds"] / 60) if "duration" in cfg else None,
        "summary": describe_automation(home, inst),
        # The app edits only the four kinds it knows, tied to one room or zone; the rest it can still switch.
        "editable": kind != "other" and one_group,
    }


def state_view(home: Home, revision: int, online: bool, order: Order | None = None) -> dict:
    """What changes from moment to moment: every light and group, and which scenes are on. Groups come in his order
    (rooms, then zones), and so do each group's lights."""
    lights = {i: light_view(home, i) for i in home.lights}
    place = {**_rank(order, "rooms"), **_rank(order, "zones")}
    groups = sorted(home.groups.values(), key=lambda g: (g.kind != "room", place.get(g.id, LAST), g.name.lower()))
    return {
        "revision": revision,
        "bridgeOnline": online,
        "groups": [group_view(home, g, lights, order) for g in groups],
        "lights": sorted(lights.values(), key=lambda v: v["name"].lower()),
        "activeSceneIds": sorted(
            s["id"] for s in home.scenes.values() if s.get("status", {}).get("active", "inactive") != "inactive"
        ),
    }


def home_view(home: Home, revision: int, online: bool, order: Order | None = None) -> dict:
    """Everything: the state plus the scenes and automations, which change rarely. Each room's scenes and the
    automations come in his order; anything he hasn't placed follows by name."""
    scene_place = {gid: _rank(order, f"scenes:{gid}") for gid in home.groups}
    automation_place = _rank(order, "automations")
    return {
        **state_view(home, revision, online, order),
        "scenes": sorted(
            (scene_view(s) for s in home.scenes.values() if s["group"]["rid"] in home.groups),
            key=lambda v: (scene_place[v["groupId"]].get(v["id"], LAST), v["name"].lower()),
        ),
        "automations": sorted(
            (automation_view(home, a) for a in home.automations.values()),
            key=lambda v: (automation_place.get(v["id"], LAST), v["name"].lower()),
        ),
        "sunset": (home.sunset or "")[:5] or None,
    }


def is_structural(message_type: str, resource: dict) -> bool:
    """Whether a bridge event changes what home_view adds over state_view (scenes, automations, the room list)."""
    kind = resource.get("type")
    if kind in ("light", "grouped_light", "zigbee_connectivity"):
        return message_type != "update" or "metadata" in resource
    if kind == "scene":
        return message_type != "update" or not set(resource) <= STATE_ONLY_SCENE_KEYS
    return kind in ("room", "zone", "device", "behavior_instance", "behavior_script", "geolocation", "bridge")
