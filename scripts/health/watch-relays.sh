#!/usr/bin/env bash
# watch-relays.sh — Observe-only TCP reachability for pool relays.
#
# READ-ONLY. Never restarts pods / never writes node config.
# Alerts Discord on DOWN and RECOVERY transitions (optional webhook).
#
# Usage:
#   RELAYS='relaynode1.volcyada.com:3002:mainnet1 ...' \
#   DISCORD_WEBHOOK=... ./watch-relays.sh
#
# Env:
#   RELAYS            space-separated host:port[:label]
#   DISCORD_WEBHOOK   optional
#   CONNECT_TIMEOUT   seconds (default 3)
#   STATE_FILE        optional local checkpoint path

set -euo pipefail

CONNECT_TIMEOUT="${CONNECT_TIMEOUT:-3}"
DISCORD_WEBHOOK="${DISCORD_WEBHOOK:-}"
STATE_FILE="${STATE_FILE:-}"
RELAYS="${RELAYS:-}"

if [ -z "$RELAYS" ]; then
  echo "ERROR: set RELAYS='host:port[:label] ...'" >&2
  exit 2
fi

notify() {
  local msg="$1"
  echo "$msg"
  [ -z "$DISCORD_WEBHOOK" ] && return 0
  local esc
  esc=$(printf '%s' "$msg" | sed 's/\\/\\\\/g; s/"/\\"/g' | sed ':a;N;$!ba;s/\n/\\n/g')
  curl -sf -H 'Content-Type: application/json' -d "{\"content\":\"${esc}\"}" "$DISCORD_WEBHOOK" >/dev/null \
    && echo Discord_ok || echo Discord_warn
}

probe() {
  local host="$1" port="$2"
  timeout "$CONNECT_TIMEOUT" bash -c "echo >/dev/tcp/${host}/${port}" 2>/dev/null
}

DOWN_LIST=()
UP_LIST=()
REPORT=()

for spec in $RELAYS; do
  host=${spec%%:*}
  rest=${spec#*:}
  port=${rest%%:*}
  label=${rest#"$port"}
  label=${label#:}
  label=${label:-"$host:$port"}
  if probe "$host" "$port"; then
    UP_LIST+=("$label")
    REPORT+=("UP  $label ($host:$port)")
  else
    DOWN_LIST+=("$label")
    REPORT+=("DOWN $label ($host:$port)")
  fi
done

printf '%s\n' "${REPORT[@]}"
echo "summary up=${#UP_LIST[@]} down=${#DOWN_LIST[@]}"

DOWN_KEY=$(printf '%s\n' "${DOWN_LIST[@]:-}" | sort | paste -sd, -)
PREV=""
if [ -n "$STATE_FILE" ] && [ -f "$STATE_FILE" ]; then
  PREV=$(cat "$STATE_FILE" 2>/dev/null || true)
fi

if [ "${#DOWN_LIST[@]}" -gt 0 ]; then
  if [ "$PREV" != "down:$DOWN_KEY" ]; then
    notify "🔴 Relay offline ($(printf '%s' "${DOWN_LIST[*]}" | tr ' ' ', '))
checked from watcher — TCP timeout ${CONNECT_TIMEOUT}s. Observe-only."
  else
    echo "STATUS=still_down (suppressed duplicate alert)"
  fi
  NEW="down:$DOWN_KEY"
elif [ -n "$PREV" ] && [[ "$PREV" == down:* ]]; then
  notify "✅ Relays recovered — all ${#UP_LIST[@]} targets reachable again."
  NEW="up"
else
  echo "STATUS=all_up"
  NEW="up"
fi

if [ -n "$STATE_FILE" ]; then
  mkdir -p "$(dirname "$STATE_FILE")"
  printf '%s\n' "$NEW" >"$STATE_FILE"
fi

exit 0
