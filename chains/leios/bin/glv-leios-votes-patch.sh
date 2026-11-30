#!/usr/bin/env bash
# Adds a "LEIOS VOTES (24h)" panel to Koios gLiveView, under BLOCK PRODUCTION.
# The panel reads ${CNODE_HOME}/logs/leios-votes.state (written by
# leios-votes-state.sh from cron) and only shows up when that file exists.
#
# Usage:  bash glv-leios-votes-patch.sh [/path/to/gLiveView.sh]
# Re-run after gLiveView updates itself (the update replaces the file).
set -euo pipefail

CNODE_HOME="${CNODE_HOME:-/opt/cardano/cnode}"
GLV="${1:-${CNODE_HOME}/scripts/gLiveView.sh}"

[ -f "$GLV" ] || { echo "gLiveView not found: $GLV" >&2; exit 1; }
if grep -q 'LEIOS_VOTES_PANEL' "$GLV"; then echo "already patched: $GLV"; exit 0; fi
grep -q '^    if \[\[ "${MITHRIL_SIGNER_ENABLED}" == "Y" \]\]; then' "$GLV" \
  || { echo "anchor line not found, gLiveView layout changed?" >&2; exit 1; }

PANEL=$(mktemp)
trap 'rm -f "$PANEL" "${GLV}.new"' EXIT
cat > "$PANEL" <<'PANEL_EOF'
    # LEIOS_VOTES_PANEL
    if [[ -f "${CNODE_HOME}/logs/leios-votes.state" ]]; then
      lv_voted=0; lv_not_voted=0; lv_too_late=0; lv_tip_not_announce=0; lv_coverage=0; lv_updated=0; lv_last_vote=0
      while IFS='=' read -r lv_k lv_v; do
        case ${lv_k} in voted|not_voted|too_late|tip_not_announce|coverage|updated|last_vote) [[ ${lv_v} =~ ^[0-9]+$ ]] && printf -v "lv_${lv_k}" '%s' "${lv_v}" ;; esac
      done < "${CNODE_HOME}/logs/leios-votes.state"
      lv_now=$(printf '%(%s)T' -1)
      lv_total=$(( lv_voted + lv_not_voted ))
      [[ ${lv_total} -gt 0 ]] && lv_rate=$(( lv_voted * 100 / lv_total )) || lv_rate=0
      if   [[ ${lv_total} -eq 0 ]]; then lv_rate_fmt="${style_values_1}"
      elif [[ ${lv_rate} -ge 90 ]]; then lv_rate_fmt="${style_status_1}"
      elif [[ ${lv_rate} -ge 75 ]]; then lv_rate_fmt="${style_status_2}"
      else lv_rate_fmt="${style_status_3}"; fi
      if [[ ${lv_last_vote} -gt 0 ]]; then
        lv_age=$(( lv_now - lv_last_vote ))
        if   [[ ${lv_age} -lt 3600 ]]; then lv_last="$(( lv_age / 60 ))m ago"
        elif [[ ${lv_age} -lt 86400 ]]; then lv_last="$(( lv_age / 3600 ))h ago"
        else lv_last="$(( lv_age / 86400 ))d ago"; fi
      else lv_last="-"; fi
      [[ $(( lv_now - lv_updated )) -gt 900 ]] && lv_last_fmt="${style_status_3}" lv_last="stale" || lv_last_fmt="${style_values_1}"
      printf "${VL}- ${style_info}LEIOS VOTES (24h)${NC} " && printf "%0.s-" $(seq $((width-21))) && closeRow
      printf "${VL} Voted      : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_voted}"
      mvThreeSecond
      printf "Not voted  : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_not_voted}"
      mvThreeThird
      printf "Vote rate  : ${lv_rate_fmt}%-${three_col_value_width}s${NC}" "${lv_rate}%"
      closeRow
      printf "${VL} Too late   : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_too_late}"
      mvThreeSecond
      printf "No tip ann : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_tip_not_announce}"
      mvThreeThird
      printf "Last vote  : ${lv_last_fmt}%-${three_col_value_width}s${NC}" "${lv_last}"
      closeRow
      if [[ ${lv_coverage} -lt 95 ]]; then
        printf "${VL} ${style_info}%s${NC}" "Tally covers ${lv_coverage}% of the last 24h (counter started or was down)"
        closeRow
      fi
    fi
PANEL_EOF

awk -v fn="$PANEL" '
  BEGIN { while ((getline line < fn) > 0) repl = repl line "\n" }
  /^    if \[\[ "\$\{MITHRIL_SIGNER_ENABLED\}" == "Y" \]\]; then/ && !done { printf "%s", repl; done = 1 }
  { print }
' "$GLV" > "${GLV}.new"
bash -n "${GLV}.new" || { echo "patched file failed syntax check, original left alone" >&2; exit 1; }
cp -a "$GLV" "${GLV}.bak-leiosvotes"
chmod --reference="$GLV" "${GLV}.new"
mv "${GLV}.new" "$GLV"
echo "patched: $GLV (backup: ${GLV}.bak-leiosvotes)"
