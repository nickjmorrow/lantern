#!/bin/zsh
# Gives a device its own token for the lights service, with no typing on the device. Never prints the token.
#   ops/provision-device.sh iphone ios <device-id>   # into the iPhone app's Documents folder, over devicectl
#   ops/provision-device.sh mac mac                  # this Mac: ~/Library/Application Support/Lights
# The token is made on the home server (in ~/lights/tokens.json, 600) if that device has none yet. The app moves
# connection.json into its Keychain at its next launch and deletes it. LIGHTS_URL is the tailnet address.
set -euo pipefail
name=${1:?device name}; kind=${2:?ios or mac}
host=${LIGHTS_DEPLOY_HOST:?set it to the ssh name of the home server}
url=${LIGHTS_URL:?the service address on the tailnet, e.g. https://<server>.<tailnet>.ts.net:8465}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT; chmod 700 "$tmp"
ssh "$host" "python3 - '$name'" > "$tmp/token" <<'PY'
import json, os, secrets, sys
from pathlib import Path
name = sys.argv[1]
path = Path.home() / "lights" / "tokens.json"
path.parent.mkdir(mode=0o700, exist_ok=True)
tokens = json.loads(path.read_text()) if path.exists() else {}
token = next((t for t, label in tokens.items() if label == name), None)
if token is None:
    token = secrets.token_urlsafe(32)
    tokens[token] = name
    path.write_text(json.dumps(tokens, indent=1))
os.chmod(path, 0o600)
sys.stdout.write(token)
PY
(umask 077; python3 -c 'import json,sys; print(json.dumps({"url": sys.argv[1], "token": open(sys.argv[2]).read().strip()}))' \
  "$url" "$tmp/token" > "$tmp/connection.json")
case $kind in
  ios)
    device=${3:?device id}
    xcrun devicectl device copy to --device "$device" --source "$tmp/connection.json" --destination Documents/connection.json \
      --domain-type appDataContainer --domain-identifier com.nicholai.lights.ios >/dev/null
    ;;
  mac)
    dir="$HOME/Library/Application Support/Lights"
    mkdir -p "$dir"; chmod 700 "$dir"
    (umask 077; cp "$tmp/connection.json" "$dir/connection.json")
    ;;
  *) echo "kind must be ios or mac" >&2; exit 1 ;;
esac
echo "connection for $name left for the app; it moves into the Keychain at next launch"
