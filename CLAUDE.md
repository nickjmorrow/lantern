# Lantern

His own app for the Philips Hue lights: a small service beside the Hue code on the home server, and an iPhone and Mac app (SwiftUI, SharedUI). Plan and design: `README.md`, `docs/design.md`.

- The product is called Lantern. The name lives in one place, `APP_NAME` in `App/project.yml`; code says `Brand.name`. The folder, packages, targets and bundle ids stay `lights`.
- This repo is public. Nothing personal in it: sample data, tests and docs use invented room, light and scene names only. No addresses, hostnames, device ids, tokens or bridge keys; machine-specific values go in the ignored `.env` and `CLAUDE.local.md`.
- Before calling a change done, run `scripts/check` (ruff, SwiftFormat, SwiftLint, SharedUI lint, server tests, Kit tests, both app builds). `scripts/check --fast` is format and lint only.
- Before writing or changing UI, read SharedUI's `AGENTS.md` (`~/Projects/shared-ui`). Not a copy of Philips' design: no Hue names, icons or scene photos.
- The server imports life-mcp's `hue/` folder as a library (`server/lights/lifehue.py`); never edit life-mcp from here. It runs with life-mcp's Python: `scripts/serve-sample` (made-up home on 127.0.0.1:8801, no bridge, no token).
- Tests never touch the real bridge: `server/lights/fake_bridge.py` stands in. `scripts/sim-snapshot` and `scripts/mac-snapshot` draw the apps on sample data without showing a window; `scripts/ui-test` taps the iPhone app in a headless simulator and checks each tap on the sample server. All three use the simulator `lights-iphone` and shut it down.
- The real bridge (`--backend bridge`) runs only on the home server. Deploy with `ops/deploy.sh`; install the Mac app only with `scripts/install-mac` and the iPhone app with `scripts/install-iphone`.
