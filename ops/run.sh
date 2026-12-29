#!/bin/zsh
# Launched by launchd (com.nicholai.lights) on the home server. The bridge address and key come from ~/.zshrc.local
# at run time (HUE_BRIDGE_IP, HUE_APP_KEY, the same ones life-mcp's Hue tools use), never from this repo or the
# plist. Listens on 127.0.0.1 only; `tailscale serve` (tailnet only) puts it on the private network.
source ~/.zshrc.local
life=~/Projects/life-mcp/server
export LIFE_MCP_HUE=~/Projects/life-mcp/hue
cd "${0:A:h}/../server"
exec /opt/homebrew/bin/uv run --quiet --frozen --project "$life" \
  python -m lights.serve --backend bridge --tokens ~/lights/tokens.json --order ~/lights/order.json --port "${LIGHTS_PORT:-8801}"
