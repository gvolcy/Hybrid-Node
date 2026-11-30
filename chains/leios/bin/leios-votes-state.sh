#!/usr/bin/env bash
# Tallies Leios votes from the node's journal and writes rolling 24h totals to
# ${CNODE_HOME}/logs/leios-votes.state for the gLiveView LEIOS VOTES panel.
#
# Reads only new journal lines each run (journalctl cursor), so it stays cheap
# even though Leios BPs log a lot. Run it from cron every 5 minutes, e.g.
#   */5 * * * * root CNODE_HOME=/opt/cardano/cnode /usr/local/bin/leios-votes-state.sh
#
# Settings (env): CNODE_HOME, CNODE_UNIT (default cnode.service),
#                 LEIOS_VOTES_DIR (default ${CNODE_HOME}/logs/leios-votes)
set -euo pipefail

CNODE_HOME="${CNODE_HOME:-/opt/cardano/cnode}"
UNIT="${CNODE_UNIT:-cnode.service}"
DIR="${LEIOS_VOTES_DIR:-${CNODE_HOME}/logs/leios-votes}"
STATE="${CNODE_HOME}/logs/leios-votes.state"
RUNS="$DIR/runs.csv"      # epoch,voted,not_voted,too_late,tip_not_announce,other
CURSOR="$DIR/journal.cursor"

mkdir -p "$DIR"
now=$(date -u +%s)

# First run: start from 5 minutes ago instead of replaying the whole journal.
since=()
[ -f "$CURSOR" ] || since=(--since "-5min")

read -r v n t c o last < <(
  journalctl -u "$UNIT" --cursor-file="$CURSOR" "${since[@]}" -o cat --no-pager 2>/dev/null \
  | grep -E '"kind":"Leios(Not)?Voted"' \
  | awk '
      match($0, /"at":"[0-9-]+T[0-9:]+/) { ts = substr($0, RSTART + 6, 19) }
      /"kind":"LeiosVoted"/ { v++; if (ts > last) last = ts; next }
      { n++
        if      (/"reason":"tooLate"/)                 t++
        else if (/"reason":"chainTipDoesNotAnnounce"/) c++
        else                                           o++ }
      END { printf "%d %d %d %d %d %s\n", v, n, t, c, o, (last == "" ? "-" : last) }'
)
echo "$now,$v,$n,$t,$c,$o" >> "$RUNS"

# Keep 24h of runs.
cutoff=$(( now - 86400 ))
awk -F, -v c="$cutoff" '$1 >= c' "$RUNS" > "$RUNS.tmp" && mv "$RUNS.tmp" "$RUNS"

last_vote=0
if [ "$last" != "-" ]; then
  last_vote=$(date -u -d "${last}Z" +%s)
elif [ -f "$STATE" ]; then
  last_vote=$(awk -F= '$1 == "last_vote" { print $2 }' "$STATE")
fi

awk -F, -v now="$now" -v lv="${last_vote:-0}" '
  NR == 1 { first = $1 }
  { v += $2; n += $3; t += $4; c += $5; o += $6 }
  END {
    cov = int((now - first + 300) * 100 / 86400); if (cov > 100) cov = 100
    printf "voted=%d\nnot_voted=%d\ntoo_late=%d\ntip_not_announce=%d\nother=%d\n", v, n, t, c, o
    printf "coverage=%d\nlast_vote=%d\nupdated=%d\n", cov, lv, now
  }' "$RUNS" > "$STATE.tmp"
chmod 644 "$STATE.tmp"
mv "$STATE.tmp" "$STATE"
