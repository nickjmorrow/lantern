"""The order he gave each list (rooms, zones, a room's lights and scenes, automations), kept by the service so every
device shows the same one. The bridge has no order of its own to keep it in.

One JSON file of {list: [ids]}. Anything not in a list's order comes after what is, by name.
"""

import json
import os
import re
from pathlib import Path

from .lifehue import HueError

WHOLE_LISTS = ("rooms", "zones", "automations")
PER_GROUP = ("lights", "scenes")
MAX_IDS = 500
ID = re.compile(r"^[A-Za-z0-9_-]{1,64}$")


def parse(name) -> tuple[str, str | None]:
    """A list's name as (kind, group id): "rooms", "zones", "automations", "lights:<group>" or "scenes:<group>"."""
    if isinstance(name, str):
        if name in WHOLE_LISTS:
            return name, None
        kind, _, group_id = name.partition(":")
        if kind in PER_GROUP and ID.match(group_id):
            return kind, group_id
    raise HueError("A list is rooms, zones, automations, lights:<room id> or scenes:<room id>.")


def clean(ids) -> list[str]:
    ok = isinstance(ids, list) and len(ids) <= MAX_IDS and all(isinstance(i, str) and ID.match(i) for i in ids)
    if not ok or len(set(ids)) != len(ids):
        raise HueError(f"An order is a list of up to {MAX_IDS} different ids.")
    return ids


class OrderStore:
    """`path` None keeps the order in memory only (the made-up home)."""

    def __init__(self, path: Path | None = None):
        self.path = Path(path) if path else None
        self.lists: dict[str, list[str]] = {}
        self.problem: str | None = None
        if self.path and self.path.exists():
            try:
                held = json.loads(self.path.read_text())
                self.lists = {name: clean(ids) for name, ids in held.items() if parse(name)}
            except (OSError, ValueError, AttributeError, HueError) as e:
                # Unreadable: start from no order and leave the file alone, so it can be looked at.
                self.problem = type(e).__name__
                self.path = self.path.with_suffix(".new.json")

    def set(self, name: str, ids: list[str]) -> None:
        lists = {**self.lists, name: ids}
        if self.path:
            part = self.path.with_name(self.path.name + ".part")
            try:
                part.write_text(json.dumps(lists, indent=1))
                os.replace(part, self.path)
            except OSError as e:
                raise OrderNotSaved(type(e).__name__) from e
        self.lists = lists


class OrderNotSaved(Exception):
    """The order file couldn't be written; the order in memory is unchanged."""
