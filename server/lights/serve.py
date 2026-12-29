"""Starts the service. It listens on 127.0.0.1 only; `tailscale serve` puts it on the private network.

python -m lights.serve --backend sample                      # a made-up home, no bridge, no token
python -m lights.serve --backend bridge --tokens <file>      # the real bridge (home server; needs his yes)
"""

import argparse
import asyncio
import contextlib
import os
from pathlib import Path

import uvicorn

from . import sample
from .api import TokenFile, make_app
from .events import bridge_events
from .fake_bridge import FakeBridge
from .lifehue import Bridge
from .order import OrderStore
from .service import Lights

HOST = "127.0.0.1"
DEFAULT_PORT = 8801

KEEP_ALIVE = 120


def build(backend: str, tokens: Path | None, order: Path | None = None):
    if backend == "sample":
        fake = FakeBridge(sample.resources())
        lights, source = Lights(fake.bridge(), OrderStore(order)), fake.events
    else:
        if tokens is None:
            raise SystemExit("--backend bridge needs --tokens: the real lights are never served without a token.")
        ip, key = os.environ.get("HUE_BRIDGE_IP"), os.environ.get("HUE_APP_KEY")
        if not (ip and key):
            raise SystemExit("HUE_BRIDGE_IP / HUE_APP_KEY are not set (life-mcp's hue README says how).")
        lights, source = Lights(Bridge(ip, key), OrderStore(order)), bridge_events(ip, key)

    @contextlib.asynccontextmanager
    async def lifespan(_app):
        task = asyncio.create_task(lights.follow(source))
        try:
            yield
        finally:
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task

    return make_app(lights, TokenFile(tokens) if tokens else None, lifespan)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--backend", choices=("sample", "bridge"), required=True)
    parser.add_argument("--port", type=int, default=DEFAULT_PORT)
    parser.add_argument("--tokens", type=Path, help='JSON file of {"<token>": "<device name>"}')
    parser.add_argument("--order", type=Path, help="JSON file that keeps the order of each list (default: memory only)")
    args = parser.parse_args()
    # Apps keep a connection open between taps; uvicorn's 5 s default closes it under them.
    uvicorn.run(
        build(args.backend, args.tokens, args.order),
        host=HOST,
        port=args.port,
        log_level="warning",
        timeout_keep_alive=KEEP_ALIVE,
    )


if __name__ == "__main__":
    main()
