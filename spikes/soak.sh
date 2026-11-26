#!/bin/bash
# Throwaway soak: armed with latency on (a 5 s timer), menu closed. Not the 8 h gate — a bounded run.
set -uo pipefail
cd "$(dirname "$0")/.."
APP="dist/GameMode.app/Contents/MacOS/GameMode"
PROBE="spikes/bin/rusage_probe"
fp() { "$PROBE" "$1" 1 2>/dev/null | sed -n 's/.*footprint=\([0-9]*\) bytes.*/\1/p'; }

defaults write local.gamemode gamingMode -bool true
defaults write local.gamemode networkEnabled -bool true
defaults write local.gamemode target "1.1.1.1"

"$APP" >/tmp/gm_soak.log 2>&1 &
P=$!
echo "pid=$P started $(date +%H:%M:%S)"
for minute in $(seq 1 8); do
    sleep 60
    echo "t=${minute}min footprint=$(fp "$P") fds=$(lsof -p "$P" 2>/dev/null | wc -l | tr -d ' ') cputime=$(ps -o time= -p "$P" | tr -d ' ') rss=$(ps -o rss= -p "$P" | tr -d ' ')KB"
done
echo "--- app log (empty = no warnings):"
cat /tmp/gm_soak.log
kill "$P" 2>/dev/null
wait "$P" 2>/dev/null
defaults write local.gamemode networkEnabled -bool false
defaults write local.gamemode gamingMode -bool false
echo done
