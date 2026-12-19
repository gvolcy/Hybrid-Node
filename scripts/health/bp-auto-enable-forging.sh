#!/usr/bin/env bash
# Auto-arm BP forging after tip reaches ~100% when the node was started with
# --start-as-non-producing-node (START_AS_NON_PRODUCING=true).
#
# Safe: never restarts the pod; only SIGHUP once about_to_lead is still 0.
# Idempotent: no-op when already forging or tip not ready.
#
# Usage:
#   BP_TARGETS='leios-volcy/leios-volcy:164,leios-silem/leios-silem:164' \
#     bp-auto-enable-forging.sh
#   bp-auto-enable-forging.sh dijkstra/dijkstra-bp:6 dijkstra/dijkstra-silem:6
#
# Cron (every minute):
#   * * * * * root BP_TARGETS='...' /usr/local/bin/bp-auto-enable-forging
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
LOG_TAG="bp-auto-enable-forging"
STATE_DIR="${STATE_DIR:-/var/lib/bp-auto-enable-forging}"
mkdir -p "$STATE_DIR" 2>/dev/null || STATE_DIR="/tmp/bp-auto-enable-forging"
mkdir -p "$STATE_DIR"

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) [$LOG_TAG] $*"; }

TARGETS=()
if [ "$#" -gt 0 ]; then
  TARGETS=("$@")
elif [ -n "${BP_TARGETS:-}" ]; then
  IFS=',' read -r -a TARGETS <<<"${BP_TARGETS}"
else
  log "ERROR: pass targets or set BP_TARGETS (ns/deploy:magic[,...])"
  exit 1
fi

for spec in "${TARGETS[@]}"; do
  spec="$(echo "$spec" | tr -d '[:space:]')"
  [ -n "$spec" ] || continue

  magic="${spec##*:}"
  rest="${spec%:*}"
  if [[ "$rest" == */* ]]; then
    ns="${rest%%/*}"
    deploy="${rest#*/}"
  else
    ns="$rest"
    deploy="$rest"
  fi

  state_file="${STATE_DIR}/${ns}_${deploy}.state"

  pod="$($KUBECTL -n "$ns" get pods -l "app=${deploy}" \
    -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  if [ -z "$pod" ]; then
    # fallback: deployment name match
    pod="$($KUBECTL -n "$ns" get pods --no-headers 2>/dev/null \
      | awk -v d="$deploy" '$1 ~ ("^" d "-") && $3=="Running" {print $1; exit}')"
  fi
  if [ -z "$pod" ]; then
    echo "no-pod" >"$state_file"
    continue
  fi

  tip_json="$($KUBECTL -n "$ns" exec "$pod" -- bash -lc \
    "CARDANO_NODE_SOCKET_PATH=/opt/cardano/cnode/sockets/node.socket \
     timeout 8 cardano-cli query tip --testnet-magic ${magic} 2>/dev/null" \
    2>/dev/null || true)"
  sync="$(printf '%s' "$tip_json" | python3 -c \
    'import sys,json
try:
  print(json.load(sys.stdin).get("syncProgress","0"))
except Exception:
  print("0")' 2>/dev/null || echo 0)"

  if ! awk "BEGIN {exit !(${sync}+0 >= 99.9)}" 2>/dev/null; then
    cur="syncing:${sync}"
    prev="$(cat "$state_file" 2>/dev/null || true)"
    if [ "$prev" != "$cur" ]; then
      log "${ns}/${deploy}: waiting for tip (sync=${sync}%)"
      echo "$cur" >"$state_file"
    fi
    continue
  fi

  metrics="$($KUBECTL -n "$ns" exec "$pod" -- \
    curl -sf -m4 http://127.0.0.1:12798/metrics 2>/dev/null || true)"
  about="$(printf '%s\n' "$metrics" | awk \
    '/^cardano_node_metrics_Forge_about_to_lead_counter /{print $2+0; found=1}
     END{if(!found) print 0}')"

  if [ "${about:-0}" -gt 0 ]; then
    cur="forging:about_to_lead=${about}"
    prev="$(cat "$state_file" 2>/dev/null || true)"
    if [ "$prev" != "$cur" ]; then
      log "${ns}/${deploy}: forging already armed (about_to_lead=${about})"
      echo "$cur" >"$state_file"
    fi
    continue
  fi

  # Require hot keys so SIGHUP can actually enable forging
  keys_ok="$($KUBECTL -n "$ns" exec "$pod" -- bash -lc \
    'd=/opt/cardano/cnode/priv/pool; \
     [ -f "$d/kes.skey" ] && [ -f "$d/vrf.skey" ] && [ -f "$d/op.cert" ] && echo yes || echo no' \
    2>/dev/null || echo no)"
  if [ "$keys_ok" != "yes" ]; then
    cur="missing-keys"
    prev="$(cat "$state_file" 2>/dev/null || true)"
    if [ "$prev" != "$cur" ]; then
      log "${ns}/${deploy}: tip 100% but hot keys missing — cannot auto-enable"
      echo "$cur" >"$state_file"
    fi
    continue
  fi

  log "${ns}/${deploy}: tip ${sync}% and about_to_lead=0 — sending SIGHUP to arm forging"
  if $KUBECTL -n "$ns" exec "$pod" -- bash -lc \
      'pid=$(pgrep -x cardano-node | head -1); \
       [ -n "$pid" ] || { echo no-pid; exit 1; }; \
       kill -HUP "$pid"; echo "HUP $pid"'; then
    echo "hupped:$(date -u +%Y%m%dT%H%M%SZ)" >"$state_file"
    # brief settle; next cron tick will confirm about_to_lead
    sleep 2
    about2="$($KUBECTL -n "$ns" exec "$pod" -- \
      curl -sf -m4 http://127.0.0.1:12798/metrics 2>/dev/null \
      | awk '/^cardano_node_metrics_Forge_about_to_lead_counter /{print $2+0; exit}')"
    log "${ns}/${deploy}: post-HUP about_to_lead=${about2:-?}"
  else
    log "${ns}/${deploy}: SIGHUP failed"
    echo "hup-failed" >"$state_file"
  fi
done
