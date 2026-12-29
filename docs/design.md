# How it fits together

```
iPhone app ─┐                        ┌─ life-mcp hue/ (imported: bridge client, home model, request bodies)
            ├─ HTTPS over Tailscale ─┤
Mac app ────┘   JSON + live stream   └─ lights service (127.0.0.1:8801) ── HTTPS on the home network ── Hue Bridge
```

## The service (`server/lights/`)

| File | What it does |
| --- | --- |
| `lifehue.py` | The one place life-mcp's `hue/` is imported. `LIFE_MCP_HUE` says where it is. |
| `service.py` | `Lights`: a copy of the bridge's resources in memory, patched from the bridge's events, and every change the apps can ask for. |
| `events.py` | Reads the bridge's event stream (`/eventstream/clip/v2`), reconnecting after 1 s, doubling to 30 s. |
| `model.py`, `colour.py` | Turn bridge resources into what the apps draw: groups, lights, scenes, automations, colours as hex. |
| `order.py` | The order he has put each list in, kept in one JSON file (`--order`); the bridge has no such thing. Items it doesn't name follow by name (lights: as the bridge lists them). |
| `api.py` | The HTTP routes, the token check and the live stream to the apps. |
| `serve.py` | Starts it: `--backend sample` (made-up home) or `--backend bridge` (needs `--tokens`). Always 127.0.0.1. |
| `fake_bridge.py`, `sample.py` | A stateful stand-in for the bridge, and the made-up home tests and snapshots use. |

Rules it keeps: binds to 127.0.0.1 only; with a token file every route needs `Authorization: Bearer <token>`
(compared in constant time; a missing or broken file refuses everyone); writes must be `application/json`; requests
a browser marks as cross-site are refused; logs carry ids and error kinds, never names.

### API

| Route | Body | Does |
| --- | --- | --- |
| `GET /health` | | `{ok, bridgeOnline, revision}` |
| `GET /api/home` | | Groups, lights, scenes, automations |
| `GET /api/events` | | Server-sent events: `home` (everything) when something is added, removed or renamed, `state` (groups, lights, scenes that are on) otherwise; a `: ping` every 15 s |
| `PUT /api/groups/{id}/state`, `PUT /api/lights/{id}/state` | `on`, `brightness` 1–100, `color` (hex) or `kelvin` | One request to the bridge |
| `POST /api/all-off` | | Every room off |
| `POST /api/scenes` | `name`, `groupId`, `lights` (omit to save how the room looks now) | Makes a scene |
| `GET`, `PUT`, `DELETE /api/scenes/{id}` | `name`, `lights` (only the lights to set anew; the rest stay as the bridge holds them), `saveCurrent` | Reads, changes, deletes |
| `POST /api/scenes/{id}/recall` | `brightness` (optional) | Switches it on |
| `POST /api/automations` | `kind` (`schedule`, `wake_up`, `go_to_sleep`, `timer`), `name`, `groupId`, then `at`, `days`, `fadeMinutes`, `sceneId` (null = off), `endBrightness`, `minutes` | Makes one |
| `PUT`, `DELETE /api/automations/{id}` | `enabled`, or the fields above | Changes, deletes |
| `PUT /api/order` | `list` (`rooms`, `zones`, `automations`, `lights:<group id>`, `scenes:<group id>`), `ids` in the new order | Keeps the order and sends every app a `home` event |

## The apps

- `Kit/` (LightsKit): the models, `LightsAPI`, the event-stream parser, `LatestSender` and the colour maths. No UI.
- `App/Sources/AppModel.swift`: follows `/api/events` for as long as the app is open (retrying after 1, 2, 4, 8,
  then every 15 s). A change is drawn at once and sent through `LatestSender`, which keeps only the newest value per
  room or light while a request is on its way, so a slider drag never queues. For 1.5 s after a change that room or
  light ignores the server's on and brightness, so an echo from earlier in the drag can't pull the slider back. A
  refused change is shown, logged, and the home is fetched again.
- `App/Sources/Reorder.swift`: `ReorderStack` draws every list he can reorder. A press held 0.4 s on an item's name
  starts reorder mode (not on a slider: a finger resting there is about to dim), switches and sliders are put away,
  and the same finger can drag on; a copy follows the finger over a dashed slot. The new order is drawn at once and
  held against older states until the server has it. Scenes are the exception on the iPhone: a hold there opens
  their menu (Reorder, Edit, Save how the room looks now, Delete), and once reordering a tile lifts after 0.12 s.
- Home, a room's page and Automations follow `design/reference/screens.html` (Juice direction A, generation
  `gen_tI-afeJLYoClUt-j4lRXlD5z`): a header with its own buttons, one card per room, light and automation, a glowing
  orb in the lights' colours, a fill behind a room's card as far as its brightness, and scenes as two-column tiles. A
  room or light that is off has no slider on its card. What SharedUI has no component for is in
  `App/Sources/Cards.swift`.
- The screens are SharedUI components and tokens on Lantern's own theme in SharedUI (`.lantern`: plum-black and brass in dark, warm paper and bronze in light). The only colours not from the theme are
  the lights' own (data from the bridge, through `RGB(hex:)`).
- The token is in the Keychain. `ops/provision-device.sh` leaves a one-time `connection.json` the app adopts and
  deletes, so nobody types a token.

## Putting it on a server

The commands are in the README ("Run the service on a real bridge"). `ops/run.sh` reads the bridge address and key
from the server's own shell profile at run time; neither is in this repo. The deploy refuses if the tailnet port
already serves something else or is public.
