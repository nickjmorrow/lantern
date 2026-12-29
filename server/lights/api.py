"""The HTTP API the apps talk to (docs/design.md).

Every request needs a device token. Every write must be JSON and must not come from a web page on another site.
"""

import asyncio
import hmac
import json
import sys
from collections.abc import AsyncIterator, Callable
from pathlib import Path

from starlette.applications import Starlette
from starlette.requests import Request
from starlette.responses import JSONResponse, Response, StreamingResponse
from starlette.routing import Route

from .lifehue import HueError
from .service import Lights, NotFound, log

MAX_BODY_BYTES = 64_000
KEEPALIVE_S = 15.0
COALESCE_S = 0.15  # a room command makes a burst of bridge events: send the apps one update, not ten

STATE_FIELDS = {"on", "brightness", "color", "kelvin"}
SCENE_FIELDS = {"name", "groupId", "lights"}
SCENE_EDIT_FIELDS = {"name", "lights", "saveCurrent"}
AUTOMATION_FIELDS = {"kind", "name", "groupId", "at", "days", "fadeMinutes", "sceneId", "endBrightness", "minutes"}
AUTOMATION_EDIT_FIELDS = (AUTOMATION_FIELDS - {"kind", "groupId"}) | {"enabled"}


class TokenFile:
    """The device tokens ({token: device name}), read again when the file changes, so a newly provisioned device
    works without a restart. A missing, unreadable or malformed file means no valid tokens: every request gets 401,
    and the log says so once (until the file changes)."""

    def __init__(self, path: Path):
        self.path = Path(path)
        self.stamp: tuple | None = None
        self.tokens: dict[str, str] = {}
        self.problem: str | None = None
        self()

    def _fail(self, kind: str) -> dict[str, str]:
        if self.problem != kind:
            sys.stderr.write(f"tokens: {kind}; every request is refused until a device is provisioned\n")
            self.problem = kind
        self.tokens, self.stamp = {}, None
        return self.tokens

    def __call__(self) -> dict[str, str]:
        try:
            stat = self.path.stat()
        except FileNotFoundError:
            return self._fail("no token file")
        except OSError as e:
            return self._fail(f"token file unreadable ({type(e).__name__})")
        stamp = (stat.st_mtime_ns, stat.st_size)
        if stamp == self.stamp:
            return self.tokens
        try:
            tokens = json.loads(self.path.read_text())
        except (OSError, ValueError) as e:
            return self._fail(f"token file unreadable ({type(e).__name__})")
        if not isinstance(tokens, dict) or not all(isinstance(t, str) and t for t in tokens):
            return self._fail("token file malformed")
        self.tokens, self.stamp, self.problem = tokens, stamp, None
        return self.tokens


def _error(status: int, message: str) -> JSONResponse:
    return JSONResponse({"error": message}, status_code=status)


def _authorized(request: Request, tokens: Callable[[], dict[str, str]] | None) -> bool:
    if tokens is None:  # the sample home on this machine only
        return True
    given = request.headers.get("Authorization", "").removeprefix("Bearer ").strip().encode()
    ok = False
    for token in tokens():  # check every token, so the time taken doesn't say which one was close
        ok |= hmac.compare_digest(given, token.encode())
    return ok


def _cross_site(request: Request) -> bool:
    """A browser sending a write from another site. The apps send neither header."""
    site = request.headers.get("Sec-Fetch-Site")
    return "Origin" in request.headers or (site is not None and site not in ("same-origin", "none"))


async def _fields(request: Request, allowed: set[str]) -> dict:
    raw = await request.body()
    if len(raw) > MAX_BODY_BYTES:
        raise HueError("Request too large.")
    try:
        body = json.loads(raw) if raw else {}
    except ValueError as e:
        raise HueError("Body must be JSON.") from e
    if not isinstance(body, dict):
        raise HueError("Body must be a JSON object.")
    unknown = set(body) - allowed
    if unknown:
        raise HueError("Unknown field: " + ", ".join(sorted(unknown)) + ".")
    return body


def _sse(event: str, body: dict) -> str:
    return f"event: {event}\ndata: {json.dumps(body, separators=(',', ':'))}\n\n"


async def event_stream(lights: Lights, keepalive: float = KEEPALIVE_S) -> AsyncIterator[str]:
    """What an app hears while it is open: the whole home first and whenever scenes, automations or rooms change;
    otherwise just the state, each time a light changes anywhere."""
    revision = structure = -1
    while True:
        if lights.structure != structure:
            structure, revision = lights.structure, lights.revision
            yield _sse("home", lights.home_view())
        elif lights.revision != revision:
            revision = lights.revision
            yield _sse("state", lights.state_view())
        if await lights.wait(revision, keepalive):
            await asyncio.sleep(COALESCE_S)
        else:
            yield ": ping\n\n"


def make_app(lights: Lights, tokens: Callable[[], dict[str, str]] | None, lifespan=None) -> Starlette:
    def route(path: str, method: str, handler, allowed: set[str] | None = None) -> Route:
        async def endpoint(request: Request) -> Response:
            if not _authorized(request, tokens):
                return _error(401, "Not signed in.")
            if method != "GET":
                if _cross_site(request):
                    return _error(403, "Cross-site requests are refused.")
                if request.headers.get("Content-Type", "").split(";")[0].strip().lower() != "application/json":
                    return _error(415, "Send JSON (Content-Type: application/json).")
            try:
                body = await _fields(request, allowed or set()) if method != "GET" else {}
                result = await handler(request.path_params, body)
            except NotFound as e:
                return _error(404, str(e))
            except HueError as e:
                log("refused", route=handler.__name__, error=type(e).__name__)
                return _error(400, str(e))
            return result if isinstance(result, Response) else JSONResponse(result or {"ok": True})

        return Route(path, endpoint, methods=[method])

    async def health(_p, _b):
        return {"ok": True, "bridgeOnline": lights.online, "revision": lights.revision}

    async def home(_p, _b):
        return lights.home_view()

    async def events(_p, _b):
        headers = {"Cache-Control": "no-cache", "X-Accel-Buffering": "no"}
        return StreamingResponse(event_stream(lights), media_type="text/event-stream", headers=headers)

    async def set_group(p, b):
        await lights.set_group(p["id"], **b)

    async def set_light(p, b):
        await lights.set_light(p["id"], **b)

    async def all_off(_p, _b):
        await lights.all_off()

    async def create_scene(_p, b):
        return {"id": await lights.create_scene(b.get("name"), b.get("groupId"), b.get("lights"))}

    async def scene(p, _b):
        return lights.scene_detail(p["id"])

    async def update_scene(p, b):
        await lights.update_scene(p["id"], b.get("name"), b.get("lights"), bool(b.get("saveCurrent")))

    async def delete_scene(p, _b):
        await lights.delete_scene(p["id"])

    async def recall_scene(p, b):
        await lights.recall_scene(p["id"], b.get("brightness"))

    async def create_automation(_p, b):
        automation_id = await lights.create_automation(
            b.get("kind"),
            b.get("name"),
            b.get("groupId"),
            at=b.get("at"),
            days=b.get("days"),
            fade_minutes=b.get("fadeMinutes"),
            scene_id=b.get("sceneId"),
            end_brightness=b.get("endBrightness"),
            minutes=b.get("minutes"),
        )
        return {"id": automation_id}

    async def update_automation(p, b):
        await lights.update_automation(p["id"], **b)

    async def delete_automation(p, _b):
        await lights.delete_automation(p["id"])

    async def set_order(_p, b):
        lights.set_order(b.get("list"), b.get("ids"))

    routes = [
        route("/health", "GET", health),
        route("/api/home", "GET", home),
        route("/api/events", "GET", events),
        route("/api/groups/{id}/state", "PUT", set_group, STATE_FIELDS),
        route("/api/lights/{id}/state", "PUT", set_light, STATE_FIELDS),
        route("/api/all-off", "POST", all_off),
        route("/api/scenes", "POST", create_scene, SCENE_FIELDS),
        route("/api/scenes/{id}", "GET", scene),
        route("/api/scenes/{id}", "PUT", update_scene, SCENE_EDIT_FIELDS),
        route("/api/scenes/{id}", "DELETE", delete_scene),
        route("/api/scenes/{id}/recall", "POST", recall_scene, {"brightness"}),
        route("/api/automations", "POST", create_automation, AUTOMATION_FIELDS),
        route("/api/automations/{id}", "PUT", update_automation, AUTOMATION_EDIT_FIELDS),
        route("/api/automations/{id}", "DELETE", delete_automation),
        route("/api/order", "PUT", set_order, {"list", "ids"}),
    ]
    return Starlette(routes=routes, lifespan=lifespan)
