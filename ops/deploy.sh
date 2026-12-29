#!/bin/zsh
# Run on the Mac: test, copy the server to the home server, (re)start the service. Host: LIGHTS_DEPLOY_HOST (its ssh
# name). The first run also installs the launchd agent, makes ~/lights (700, for the device tokens) and the
# tailnet-only `tailscale serve` on LIGHTS_TAILNET_PORT (default 8465). Never Funnel. The deploy refuses if the port
# is already served to something else. This starts an always-on service that can change the real lights: it needs
# the owner's yes first (see CLAUDE.md).
set -euo pipefail
cd "${0:A:h}/.."
host=${LIGHTS_DEPLOY_HOST:?set it to the ssh name of the home server}
port=${LIGHTS_TAILNET_PORT:-8465}
scripts/py -W ignore -m unittest discover -s tests -t . >/dev/null 2>&1 || { echo "server tests fail"; exit 1; }
rsync -az --delete --exclude '__pycache__' --exclude 'tests/' server ops "${host}:Projects/lights/"
ssh "$host" 'zsh -lc "
  set -e
  ts=/Applications/Tailscale.app/Contents/MacOS/Tailscale
  mkdir -p ~/Library/Logs ~/lights && chmod 700 ~/lights
  plist=~/Library/LaunchAgents/com.nicholai.lights.plist
  if ! cmp -s ~/Projects/lights/ops/com.nicholai.lights.plist \$plist; then
    launchctl bootout gui/\$(id -u)/com.nicholai.lights 2>/dev/null || true
    for i in {1..20}; do launchctl print gui/\$(id -u)/com.nicholai.lights >/dev/null 2>&1 || break; sleep 0.5; done
    cp ~/Projects/lights/ops/com.nicholai.lights.plist \$plist
    launchctl bootstrap gui/\$(id -u) \$plist
  else
    launchctl kickstart -k gui/\$(id -u)/com.nicholai.lights
  fi
  target=\$(~/Projects/lights/ops/serve-target.sh '$port')
  if [[ -n \$target && \$target != http://127.0.0.1:8801 ]]; then
    echo \"tailnet port '$port' already serves \$target: refusing\"; exit 1
  fi
  \$ts serve status | grep -q \":'$port' \" || \$ts serve --bg --https='$port' http://127.0.0.1:8801 >/dev/null
  if \$ts funnel status 2>/dev/null | grep -E \":'$port'( |\$)\" | grep -qi funnel; then
    \$ts funnel --https='$port' off >/dev/null 2>&1 || true
    echo \"port '$port' was public: turned its funnel off; refusing to finish the deploy, check it by hand\"; exit 1
  fi
"'
for i in {1..20}; do
  ssh "$host" 'curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8801/health' 2>/dev/null | grep -q 401 && break
  sleep 2
done
ssh "$host" 'curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:8801/health' | grep -q 401 \
  && echo "lights is up on the server (needs a token)" || { ssh "$host" 'tail -30 ~/Library/Logs/lights.log'; exit 1; }
