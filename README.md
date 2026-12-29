# Lantern

<img src="App/Mac/Assets.xcassets/AppIcon.appiconset/icon-256@1x.png" width="96" align="right" alt="Lantern app icon">

An iPhone and Mac app for Philips Hue lights, with a small self-hosted service that sits between the apps and the Hue
Bridge. It covers what the Hue app is used for day to day (rooms, scenes, schedules) in its own design, on the local
network or over Tailscale, never through Philips' cloud. The Hue app stays for bridge setup and firmware updates.

<img src="design/shots/lantern.jpg" width="720" alt="Lantern on iPhone, showing a made-up home">

## What it does

- **Rooms and zones**: each one a card drawn in the colours its lights show now, with a switch and, when it is on, a
  brightness slider (1 to 100). All off for the whole home.
- **Colour and white**: a room or a single light takes a colour or a white temperature from a strip of tones.
- **Scenes**: switch one on, make one from picked colours or from how the room looks now, edit and delete. An edit
  sends only the lights that changed, so a scene made in the Hue app keeps what Lantern doesn't draw (an effect on a
  light).
- **Automations**: schedules, wake-up, wind-down and timers are listed, paused, made, edited and deleted. An edit
  sends only the changed fields, so a sunset offset or a schedule that runs once survives a rename.
- **Your own order**: press and hold a room, zone, light or automation to start reordering (a scene: Reorder in its
  hold menu), drag it by any part or by its grip, then Done. The service keeps the order, so every device shows the same one.
- **Live state**: a change made anywhere (a wall switch, the Hue app, another device) arrives over one server-sent
  event stream and is drawn as it happens.
- **Sliders that don't fight back**: a drag is drawn at once and only the newest value per room is sent while a
  request is on its way; for 1.5 seconds afterwards the room ignores echoes from earlier in the drag.
- **Away from home**: the apps reach the service over Tailscale, one token per device, kept in the Keychain.

It does not do music or TV sync, bridge pairing, firmware, effects, gradients, renaming or moving lights, or making
rooms and zones. A timer shows its length but no countdown. There is no home-screen widget or menu bar item yet.

## How it works

```
iPhone app ─┐                        ┌─ life-mcp hue/ (imported: bridge client, home model, request bodies)
            ├─ HTTPS over Tailscale ─┤
Mac app ────┘   JSON + live stream   └─ lights service (127.0.0.1:8801) ── HTTPS on the home network ── Hue Bridge
```

- **`server/`** is one small Starlette service. It imports the `hue/` folder of
  [life-mcp](https://github.com/nickjmorrow/life-mcp) as a library (the bridge client is reused, not rewritten),
  keeps a copy of the bridge's resources in memory, patches it from the bridge's event stream, and serves a JSON API
  and a live stream. It binds to 127.0.0.1 only; `tailscale serve` puts it on the private network.
- **`Kit/`** (LightsKit, a Swift package) holds the models, the API client, the event-stream parser and the colour
  maths. No UI.
- **`App/`** is an XcodeGen project with the iPhone app, its UI tests and the Mac app, built with SwiftUI on
  [SharedUI](https://github.com/nickjmorrow/shared-ui).
- **Why a service and not the apps straight to the bridge**: the bridge is only on the home network with a
  self-signed certificate, and every device would hold the bridge key. With the service there is one holder of the
  key, one event-stream connection and one token per device.
- **The service has no accounts.** With a token file every route needs `Authorization: Bearer <token>`, compared in
  constant time; a missing or broken file refuses everyone. Writes must be `application/json`, and requests a
  browser marks as cross-site are refused. Keep it on a private network.

The routes and the rest of the design: [docs/design.md](docs/design.md).

## Tech stack

Python 3 with Starlette, uvicorn and httpx (from life-mcp's locked environment, through `uv`) for the service; Swift
5 mode, SwiftUI, SharedUI, XcodeGen, Swift Testing and XCUITest for the apps. iOS 18 and macOS 15.

## Getting started

Requirements: macOS with Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen), SwiftFormat, SwiftLint, ruff and
[uv](https://docs.astral.sh/uv/) (`brew install xcodegen swiftformat swiftlint ruff uv`), and a checkout of
[life-mcp](https://github.com/nickjmorrow/life-mcp). This repo installs no Python packages of its own.

### Run the service on a made-up home

```bash
scripts/serve-sample                 # a made-up home on http://127.0.0.1:8801 (no bridge, no token)
```

### Build the apps

```bash
scripts/generate-project.sh          # App/Lights.xcodeproj
scripts/install-mac                  # builds the Mac app and installs it in /Applications
cp .env.example .env                 # set DEVELOPMENT_TEAM, then:
scripts/install-iphone <device id>   # builds for a real iPhone and installs it (ids: xcrun devicectl list devices)
```

To build it yourself, change the bundle ids (`com.nicholai.…` in `App/project.yml`) and set your own signing team.
Each app has a Server screen for the service's address and the device's token.

### Run the service on a real bridge

```bash
LIGHTS_DEPLOY_HOST=<server> ops/deploy.sh       # tests, rsync, a launchd agent, tailnet-only `tailscale serve`
LIGHTS_URL=https://<server>.<tailnet>.ts.net:8465 ops/provision-device.sh mac mac
LIGHTS_URL=… ops/provision-device.sh iphone ios <device id>
```

The server needs life-mcp at `~/Projects/life-mcp` and Tailscale. `ops/provision-device.sh` makes the device's token
on the server and leaves a one-time `connection.json` the app moves into its Keychain, so nobody types a token.

| Variable | Read by | Meaning | Default |
| --- | --- | --- | --- |
| `HUE_BRIDGE_IP`, `HUE_APP_KEY` | `ops/run.sh`, from the server's `~/.zshrc.local` | The bridge's address and application key | none |
| `LIFE_MCP_SERVER` | `scripts/py` | life-mcp's `server/` folder (its Python environment) | `~/Projects/life-mcp/server` |
| `LIFE_MCP_HUE` | `server/lights/lifehue.py` | life-mcp's `hue/` folder | `~/Projects/life-mcp/hue` |
| `LIGHTS_PORT` | `ops/run.sh` | Local port of the service | `8801` |
| `LIGHTS_DEPLOY_HOST` | `ops/deploy.sh`, `ops/provision-device.sh` | The server's ssh name | none |
| `LIGHTS_TAILNET_PORT` | `ops/deploy.sh` | Port `tailscale serve` uses | `8465` |
| `LIGHTS_URL` | `ops/provision-device.sh` | The service's address on the tailnet | none |
| `DEVELOPMENT_TEAM` | `scripts/generate-project.sh`, from `.env` | Apple developer team id, for a real iPhone | empty |

## Tests

```bash
scripts/check        # format, lint, SharedUI's rules, 52 server tests, 19 Kit tests, both app builds
scripts/ui-test      # 21 UI tests: real taps in a headless simulator, each checked on the sample server
scripts/sim-snapshot shots home "room:Living room" automations   # the iPhone app as PNGs, headless simulator
scripts/mac-snapshot out.png home                                # a hidden test copy of the Mac app, as a PNG
```

No test touches a real bridge: the server tests run every change against a fake one
(`server/lights/fake_bridge.py`) that keeps state and sends events like the real one. The UI tests switch a room and
one light, drag brightness, scroll across a slider without changing it, pick a colour and a white, switch a scene
on, make, edit and delete a scene, make a schedule and a timer, pause, edit and rename automations, use All off, and
watch a change made elsewhere arrive. They also hold and drag rooms, zones, scenes, lights and schedules into a new order,
check it on the server and after a relaunch, and watch an order set elsewhere arrive.

## Project layout

```
server/      the service (lights/) and its tests, on a fake bridge
Kit/         LightsKit: models, API client, event-stream parser, colour maths, with tests
App/         XcodeGen project.yml, the iPhone and Mac apps (Sources/, iOS/, Mac/), UI tests
ops/         deploy to a server: launchd agent, run script, device tokens
scripts/     check, project generation, installs, sample server, headless snapshots and UI tests
docs/        design.md: how the parts fit, the API
design/      the icon's source and a picture of the apps on sample data
CLAUDE.md    notes for AI coding assistants working in this repo
```

## License

See [LICENSE](LICENSE).
