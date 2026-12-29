"""A made-up home for the fake bridge: what the apps show in the simulator and what the tests run against.
Nothing here is anyone's real home."""

from .fake_bridge import OFF_RECIPE, automation, device, group, grouped, light, scene
from .lifehue import DAYS

WARM, AMBER, VIOLET, TEAL, EMBER, SEA = (
    {"x": 0.4578, "y": 0.4101},
    {"x": 0.5614, "y": 0.4156},
    {"x": 0.2485, "y": 0.0917},
    {"x": 0.1700, "y": 0.3400},
    {"x": 0.6400, "y": 0.3300},
    {"x": 0.1600, "y": 0.2300},
)

# (light id, name, room, kind, on, brightness, xy or mirek)
LIGHTS = [
    ("l-floor", "Floor lamp", "living", "color", True, 70.0, AMBER),
    ("l-ceiling", "Ceiling", "living", "white", True, 80.0, 370),
    ("l-shelf", "Shelf strip", "living", "color", True, 45.0, WARM),
    ("l-reading", "Reading lamp", "living", "white", False, 60.0, 400),
    ("l-counter", "Counter", "kitchen", "white", True, 80.0, 230),
    ("l-island", "Island", "kitchen", "white", True, 80.0, 230),
    ("l-desk", "Desk lamp", "studio", "color", True, 40.0, VIOLET),
    ("l-wall", "Wall wash", "studio", "color", True, 40.0, TEAL),
    ("l-hall", "Hall ceiling", "hallway", "dim", False, 100.0, None),
    ("l-bed-left", "Reading left", "bedroom", "color", False, 30.0, WARM),
    ("l-bed-right", "Reading right", "bedroom", "color", False, 30.0, WARM),
]
ROOMS = [
    ("living", "Living room", "living_room"),
    ("kitchen", "Kitchen", "kitchen"),
    ("studio", "Studio", "studio"),
    ("hallway", "Hallway", "hallway"),
    ("bedroom", "Bedroom", "bedroom"),
]
ZONES = [
    ("downstairs", "Downstairs", ["l-floor", "l-ceiling", "l-shelf", "l-reading", "l-counter", "l-island"]),
    ("corner", "Evening corner", ["l-floor", "l-reading"]),
]
SCRIPTS = [
    ("script-schedule", "Schedule"),
    ("script-wake", "Basic wake up routine"),
    ("script-sleep", "Go to sleep routines"),
    ("script-timer", "Timers"),
    ("script-home", "Coming home"),
]


def _on(brightness, xy=None, mirek=None):
    action = {"on": {"on": True}, "dimming": {"brightness": float(brightness)}}
    if xy:
        action["color"] = {"xy": xy}
    if mirek:
        action["color_temperature"] = {"mirek": mirek}
    return action


OFF = {"on": {"on": False}}
LIVING = ("l-floor", "l-ceiling", "l-shelf", "l-reading")


def _living(floor, ceiling, shelf, reading):
    return dict(zip(LIVING, (floor, ceiling, shelf, reading), strict=True))


SCENES = [
    (
        "s-relax",
        "Relax",
        "living",
        "room",
        _living(_on(55, AMBER), _on(40, mirek=420), _on(45, WARM), _on(35, mirek=440)),
    ),
    ("s-read", "Read", "living", "room", _living(_on(80, mirek=300), _on(90, mirek=290), OFF, _on(100, mirek=280))),
    (
        "s-concentrate",
        "Concentrate",
        "living",
        "room",
        _living(_on(100, mirek=230), _on(100, mirek=230), OFF, _on(100, mirek=230)),
    ),
    ("s-nightlight", "Nightlight", "living", "room", _living(_on(5, EMBER), OFF, _on(3, EMBER), OFF)),
    ("s-ember", "Ember", "living", "room", _living(_on(45, EMBER), _on(20, mirek=500), _on(60, AMBER), OFF)),
    ("s-tide", "Tide", "living", "room", _living(_on(50, SEA), _on(25, mirek=250), _on(60, TEAL), OFF)),
    ("s-bright", "Bright", "kitchen", "room", {"l-counter": _on(100, mirek=230), "l-island": _on(100, mirek=230)}),
    ("s-dinner", "Dinner", "kitchen", "room", {"l-counter": _on(30, mirek=440), "l-island": _on(55, mirek=400)}),
    ("s-focus", "Focus", "studio", "room", {"l-desk": _on(100, mirek=250), "l-wall": _on(60, mirek=250)}),
    ("s-aurora", "Aurora", "studio", "room", {"l-desk": _on(50, VIOLET), "l-wall": _on(50, TEAL)}),
    ("s-bed-relax", "Relax", "bedroom", "room", {"l-bed-left": _on(35, WARM), "l-bed-right": _on(35, WARM)}),
    ("s-bed-night", "Nightlight", "bedroom", "room", {"l-bed-left": _on(4, EMBER), "l-bed-right": OFF}),
    (
        "s-down-relax",
        "Relax",
        "downstairs",
        "zone",
        {
            **_living(_on(55, AMBER), _on(40, mirek=420), _on(45, WARM), OFF),
            "l-counter": _on(30, mirek=420),
            "l-island": _on(30, mirek=420),
        },
    ),
]


def _where(group_id, kind):
    return {"rid": group_id, "rtype": kind}


def _at(hour, minute):
    return {"type": "time", "time": {"hour": hour, "minute": minute}}


def _schedule(group_id, kind, recall, point, days, fade=None):
    start = {"time_point": point, **({"transition": {"minutes": fade}} if fade else {})}
    return {
        "what": [{"group": _where(group_id, kind), "recall": recall}],
        "when_extended": {"recurrence_days": days, "start_at": start},
        "where": [{"group": _where(group_id, kind)}],
    }


def resources() -> list[dict]:
    out = [{"id": "bridge", "type": "bridge", "time_zone": {"time_zone": "Europe/Lisbon"}}]
    out.append({"id": "geo", "type": "geolocation", "sun_today": {"sunset_time": "18:41:00"}})
    for light_id, name, _room, kind, on, brightness, colour in LIGHTS:
        dev = "d-" + light_id[2:]
        out.append(device(dev, name, light_id))
        out.append(
            light(
                light_id,
                dev,
                name,
                on,
                brightness,
                xy=colour if kind == "color" else None,
                mirek=colour if kind == "white" else None,
                color=kind == "color",
                ct=kind == "white",
            )
        )
        out.append(
            {
                "id": "z-" + light_id[2:],
                "type": "zigbee_connectivity",
                "owner": {"rid": dev, "rtype": "device"},
                "status": "connected",
            }
        )
    for room_id, name, archetype in ROOMS:
        children = [{"rid": "d-" + l[0][2:], "rtype": "device"} for l in LIGHTS if l[2] == room_id]
        out.append(group(room_id, "room", name, children, "g-" + room_id, archetype))
        out.append(grouped("g-" + room_id, room_id, "room"))
    for zone_id, name, light_ids in ZONES:
        out.append(group(zone_id, "zone", name, [{"rid": i, "rtype": "light"} for i in light_ids], "g-" + zone_id))
        out.append(grouped("g-" + zone_id, zone_id, "zone"))
    out.append(grouped("g-home", "bridge-home", "bridge_home"))
    out += [scene(*s) for s in SCENES]
    out += [{"id": i, "type": "behavior_script", "metadata": {"name": n, "category": "automation"}} for i, n in SCRIPTS]
    weekdays, off = DAYS[:5], {"rid": OFF_RECIPE, "rtype": "recipe"}
    bedroom = [{"group": _where("bedroom", "room")}]
    out += [
        automation(
            "a-morning",
            "script-schedule",
            "Morning",
            _schedule("living", "room", {"rid": "s-read", "rtype": "scene"}, _at(7, 0), weekdays, fade=10),
        ),
        automation(
            "a-evening",
            "script-schedule",
            "Evening",
            _schedule("downstairs", "zone", {"rid": "s-down-relax", "rtype": "scene"}, {"type": "sunset"}, DAYS),
        ),
        automation("a-night-off", "script-schedule", "Night off", _schedule("hallway", "room", off, _at(23, 30), DAYS)),
        automation(
            "a-wake",
            "script-wake",
            "Wake up",
            {
                "end_brightness": 100.0,
                "fade_in_duration": {"seconds": 1800},
                "style": "sunrise",
                "when": {"recurrence_days": weekdays, "time_point": _at(6, 45)},
                "where": bedroom,
            },
        ),
        automation(
            "a-wind-down",
            "script-sleep",
            "Wind down",
            {
                "end_state": "turn_off",
                "fade_out_duration": {"seconds": 1800},
                "style": "basic",
                "when": {"recurrence_days": DAYS, "time_point": _at(22, 30)},
                "where": bedroom,
            },
        ),
        automation(
            "a-kitchen-timer",
            "script-timer",
            "Kitchen off",
            {
                "duration": {"seconds": 720},
                "what": [{"group": _where("kitchen", "room"), "recall": off}],
                "where": [{"group": _where("kitchen", "room")}],
            },
            enabled=False,
        ),
        automation("a-coming-home", "script-home", "Coming home", {"where": [{"group": _where("hallway", "room")}]}),
    ]
    return out
