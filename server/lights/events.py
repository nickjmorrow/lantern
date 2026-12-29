"""The bridge's event stream (server-sent events at /eventstream/clip/v2): the one thing life-mcp's client lacks."""

import json
from collections.abc import AsyncIterator

import httpx

from .lifehue import HueError

CONNECT_TIMEOUT_S = 10
# The bridge can go quiet for a long time when nothing changes. After this long with nothing read, reconnect (which
# reads everything again), so a stream that died silently can't leave the apps stale for ever.
IDLE_TIMEOUT_S = 600


async def parse_sse(lines: AsyncIterator[str]) -> AsyncIterator[list[dict]]:
    """Server-sent event lines → the JSON list in each event's data. Comments and other fields are skipped."""
    data: list[str] = []
    async for line in lines:
        if line.startswith("data:"):
            data.append(line[5:].lstrip())
        elif not line.strip() and data:
            messages = json.loads("\n".join(data))
            data = []
            if isinstance(messages, list):
                yield messages


def bridge_events(ip: str, key: str, transport: httpx.AsyncBaseTransport | None = None):
    """An EventSource for Lights.follow: one long GET to the bridge, yielding each batch of messages."""

    async def source() -> AsyncIterator[list[dict]]:
        async with httpx.AsyncClient(
            verify=False,  # the bridge's cert is self-signed; it is only reached on the home network
            timeout=httpx.Timeout(CONNECT_TIMEOUT_S, read=IDLE_TIMEOUT_S),
            transport=transport,
        ) as http:
            headers = {"hue-application-key": key, "Accept": "text/event-stream"}
            async with http.stream("GET", f"https://{ip}/eventstream/clip/v2", headers=headers) as response:
                if response.status_code != 200:
                    raise HueError(f"The Hue Bridge refused the event stream (HTTP {response.status_code}).")
                async for messages in parse_sse(response.aiter_lines()):
                    yield messages

    return source
