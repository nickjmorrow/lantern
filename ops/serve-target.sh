#!/bin/zsh
# Prints what a tailnet port on this machine is served to (e.g. http://127.0.0.1:8801), or nothing if it is free.
#   ops/serve-target.sh 8465
port=${1:?port}
/Applications/Tailscale.app/Contents/MacOS/Tailscale serve status 2>/dev/null | awk -v p=":$port" '
  /^https?:\/\// { here = ($1 ~ p "$") }
  here && /proxy/ { print $NF; exit }'
