"""Shared by the tests: a fresh made-up home on a fake bridge."""

from lights import sample
from lights.fake_bridge import FakeBridge
from lights.service import Lights


async def home() -> tuple[FakeBridge, Lights]:
    fake = FakeBridge(sample.resources())
    lights = Lights(fake.bridge())
    await lights.refresh()
    fake.drain()
    fake.requests.clear()
    return fake, lights


async def settle(fake: FakeBridge, lights: Lights) -> None:
    """Hand the fake bridge's pending events to the service, as the event stream would."""
    lights.apply_events(fake.drain())


def by_id(items: list[dict], item_id: str) -> dict:
    return next(i for i in items if i["id"] == item_id)
