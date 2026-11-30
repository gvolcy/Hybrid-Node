#!/usr/bin/env bash
# watch-pool-params.sh — Observe-only watcher for stake-pool futurePoolParams.
#
# READ-ONLY. Never restarts pods, never writes node config/DB.
# Compares on-chain poolParams vs futurePoolParams and reports transitions.
#
# Usage (from a host with kubectl + a synced BP pod):
#   ./watch-pool-params.sh \
#     --namespace cardano-silem \
#     --deploy cardano-silem \
#     --pool-id pool1yze2j2m286u2evnsphkaz3uyx805wxrg9qqn9ftns43kypl45kq \
#     --network mainnet
#
# Env:
#   KUBECTL, DISCORD_WEBHOOK (optional), STATE_FILE (optional local checkpoint),
#   EXPECTED_META_HASH (optional — when current matches, treat as activated)
#
# Exit codes:
#   0  idle / pending (no failure)
#   1  activated transition detected (still success for CronJob if you want —
#      CronJobs treat non-zero as fail; we exit 0 after notifying)
#   2  hard error (kubectl / query failed)

set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NS=""
DEPLOY=""
POOL_ID=""
NETWORK="mainnet"   # mainnet | preview | preprod
MAGIC=""
STATE_FILE="${STATE_FILE:-}"
EXPECTED_META_HASH="${EXPECTED_META_HASH:-}"
DISCORD_WEBHOOK="${DISCORD_WEBHOOK:-}"

usage() {
  sed -n '2,25p' "$0" | sed 's/^# \?//'
  exit 64
}

while [ $# -gt 0 ]; do
  case "$1" in
    --namespace|-n) NS="$2"; shift 2 ;;
    --deploy|-d) DEPLOY="$2"; shift 2 ;;
    --pool-id) POOL_ID="$2"; shift 2 ;;
    --network) NETWORK="$2"; shift 2 ;;
    --expected-meta-hash) EXPECTED_META_HASH="$2"; shift 2 ;;
    --state-file) STATE_FILE="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "unknown arg: $1" >&2; usage ;;
  esac
done

[ -n "$NS" ] && [ -n "$DEPLOY" ] && [ -n "$POOL_ID" ] || usage

case "$NETWORK" in
  mainnet) MAGIC="" ;;
  preview) MAGIC=2 ;;
  preprod) MAGIC=1 ;;
  *) echo "network must be mainnet|preview|preprod" >&2; exit 64 ;;
esac

POD=$("$KUBECTL" get pods -n "$NS" -l "app=${DEPLOY}" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
if [ -z "$POD" ]; then
  echo "ERROR: no pod with label app=${DEPLOY} in ${NS}" >&2
  exit 2
fi

QUERY=(cardano-cli conway query pool-state --stake-pool-id "$POOL_ID")
if [ -n "$MAGIC" ]; then
  QUERY+=(--testnet-magic "$MAGIC")
else
  QUERY+=(--mainnet)
fi

# shellcheck disable=SC2016
RAW=$("$KUBECTL" exec -n "$NS" "$POD" -- sh -lc "
  $(printf '%q ' "${QUERY[@]}")
" 2>/dev/null) || {
  echo "ERROR: pool-state query failed on ${NS}/${POD}" >&2
  exit 2
}

# Parse with jq if present; else python
parse() {
  if command -v jq >/dev/null 2>&1; then
    echo "$RAW" | jq -r --arg pid "$POOL_ID" '
      (to_entries[0].value) as $v |
      ($v.poolParams.spsMetadata.hash // "none") as $ch |
      ($v.poolParams.spsMetadata.url // "") as $cu |
      ($v.futurePoolParams.spsMetadata.hash // empty) as $fh |
      ($v.futurePoolParams.spsMetadata.url // "") as $fu |
      [
        $ch,
        $cu,
        (if $fh == "" then "none" else $fh end),
        $fu,
        ([($v.poolParams.spsRelays // [])[] | .["single host name"] | "\(.dnsName):\(.port)"] | join(",")),
        (if $v.futurePoolParams == null then "" else
          ([($v.futurePoolParams.spsRelays // [])[] | .["single host name"] | "\(.dnsName):\(.port)"] | join(","))
         end)
      ] | @tsv
    '
  else
    python3 - "$POOL_ID" <<'PY' <<<"$RAW"
import json,sys
pid=sys.argv[1]
data=json.load(sys.stdin)
v=next(iter(data.values()))
pp=v.get("poolParams") or {}
fp=v.get("futurePoolParams")
def relays(block):
    out=[]
    for r in (block or {}).get("spsRelays") or []:
        h=r.get("single host name") or {}
        if h.get("dnsName"):
            out.append(f"{h['dnsName']}:{h.get('port')}")
    return ",".join(out)
meta=(pp.get("spsMetadata") or {})
ch=meta.get("hash") or "none"
cu=meta.get("url") or ""
if fp:
    fm=(fp.get("spsMetadata") or {})
    fh=fm.get("hash") or "none"
    fu=fm.get("url") or ""
    fr=relays(fp)
else:
    fh,fu,fr="none","",""
print("\t".join([ch,cu,fh,fu,relays(pp),fr]))
PY
  fi
}

TSV=$(parse) || { echo "ERROR: parse failed" >&2; exit 2; }
IFS=$'\t' read -r CUR_HASH CUR_URL FUT_HASH FUT_URL CUR_RELAYS FUT_RELAYS <<<"$TSV"

echo "=== pool-params watch: ${NETWORK} ${DEPLOY} (${POOL_ID}) ==="
echo "pod=${POD}"
echo "current  hash=${CUR_HASH}"
echo "current  url=${CUR_URL}"
echo "current  relays=${CUR_RELAYS}"
echo "future   hash=${FUT_HASH}"
echo "future   url=${FUT_URL}"
echo "future   relays=${FUT_RELAYS}"

notify() {
  local msg="$1"
  echo "$msg"
  if [ -n "$DISCORD_WEBHOOK" ]; then
    local payload
    payload=$(printf '{"content":%s}' "$(printf '%s' "$msg" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))')")
    curl -sf -H 'Content-Type: application/json' -d "$payload" "$DISCORD_WEBHOOK" >/dev/null \
      && echo "Discord notified" || echo "WARN: Discord post failed"
  fi
}

STATE_KEY="${NETWORK}:${DEPLOY}:${POOL_ID}"
PREV=""
if [ -n "$STATE_FILE" ] && [ -f "$STATE_FILE" ]; then
  PREV=$(grep -F "$STATE_KEY|" "$STATE_FILE" 2>/dev/null | tail -1 | cut -d'|' -f2- || true)
fi

# Build a compact fingerprint of ledger view
FP="cur=${CUR_HASH};fut=${FUT_HASH}"

if [ "$FUT_HASH" != "none" ] && [ -n "$FUT_HASH" ]; then
  echo "STATUS=pending_activation"
  NEW_STATE="pending:${FUT_HASH}"
  if [ "$PREV" != "$NEW_STATE" ]; then
    notify "⏳ **Pool params pending** (${NETWORK}/${DEPLOY})
future meta \`${FUT_HASH:0:12}…\`
relays: ${FUT_RELAYS:-?}
Activates next epoch boundary. Observe-only — no node action."
  fi
elif [ -n "$EXPECTED_META_HASH" ] && [ "$CUR_HASH" = "$EXPECTED_META_HASH" ]; then
  echo "STATUS=active_expected"
  NEW_STATE="active:${CUR_HASH}"
  if [ "$PREV" != "$NEW_STATE" ]; then
    notify "✅ **Pool params active** (${NETWORK}/${DEPLOY})
meta \`${CUR_HASH:0:12}…\`
relays: ${CUR_RELAYS}
futurePoolParams cleared."
  fi
elif [[ "$PREV" == pending:* ]]; then
  echo "STATUS=activated_transition"
  NEW_STATE="active:${CUR_HASH}"
  notify "✅ **Pool params activated** (${NETWORK}/${DEPLOY})
future cleared → current meta \`${CUR_HASH:0:12}…\`
relays: ${CUR_RELAYS}"
else
  echo "STATUS=idle"
  NEW_STATE="idle:${CUR_HASH}"
fi

if [ -n "$STATE_FILE" ]; then
  mkdir -p "$(dirname "$STATE_FILE")"
  touch "$STATE_FILE"
  # upsert line
  grep -v -F "${STATE_KEY}|" "$STATE_FILE" > "${STATE_FILE}.tmp" 2>/dev/null || true
  echo "${STATE_KEY}|${NEW_STATE}" >> "${STATE_FILE}.tmp"
  mv "${STATE_FILE}.tmp" "$STATE_FILE"
fi

exit 0
