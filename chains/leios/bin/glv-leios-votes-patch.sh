#!/usr/bin/env bash
# Adds / replaces a "LEIOS VOTES (24h)" panel in Koios gLiveView.
# Reads ${CNODE_HOME}/logs/leios-votes.state (from leios-vote-summary cron).
#
# Usage:  bash glv-leios-votes-patch.sh [/path/to/gLiveView.sh]
# Re-run after gLiveView updates itself.
set -euo pipefail

CNODE_HOME="${CNODE_HOME:-/opt/cardano/cnode}"
GLV="${1:-${CNODE_HOME}/scripts/gLiveView.sh}"

[ -f "$GLV" ] || { echo "gLiveView not found: $GLV" >&2; exit 1; }
grep -q '^    if \[\[ "${MITHRIL_SIGNER_ENABLED}" == "Y" \]\]; then' "$GLV" \
  || { echo "anchor line not found, gLiveView layout changed?" >&2; exit 1; }

PANEL=$(mktemp)
trap 'rm -f "$PANEL" "${GLV}.new"' EXIT
cat > "$PANEL" <<'PANEL_EOF'
    # LEIOS_VOTES_PANEL
    if [[ -f "${CNODE_HOME}/logs/leios-votes.state" ]]; then
      lv_voted=0; lv_not_voted=0; lv_too_late=0; lv_tip_not_announce=0
      lv_ann_late=0; lv_superseded=0; lv_not_on_cmte=0; lv_body_unav=0
      lv_equivocated=0; lv_not_accept=0; lv_eb_invalid=0; lv_no_ledger=0
      lv_txs_unav=0; lv_not_added=0; lv_unknown=0; lv_other=0
      lv_coverage=0; lv_updated=0; lv_last_vote=0
      while IFS='=' read -r lv_k lv_v; do
        case ${lv_k} in
          voted|not_voted|too_late|tip_not_announce|ann_late|superseded|not_on_cmte|body_unav|equivocated|not_accept|eb_invalid|no_ledger|txs_unav|not_added|unknown|other|coverage|updated|last_vote)
            [[ ${lv_v} =~ ^[0-9]+$ ]] && printf -v "lv_${lv_k}" '%s' "${lv_v}" ;;
        esac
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
      # row 1
      printf "${VL} Voted      : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_voted}"
      mvThreeSecond
      printf "Too late   : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_too_late}"
      mvThreeThird
      printf "Ann late   : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_ann_late}"
      closeRow
      # row 2
      printf "${VL} Not accept : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_not_accept}"
      mvThreeSecond
      printf "EB invalid : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_eb_invalid}"
      mvThreeThird
      printf "Unknown    : ${style_values_1}%-${three_col_value_width}s${NC}" "$(( lv_unknown + lv_other ))"
      closeRow
      # row 3
      printf "${VL} Not voted  : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_not_voted}"
      mvThreeSecond
      printf "No tip ann : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_tip_not_announce}"
      mvThreeThird
      printf "Not on cmte: ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_not_on_cmte}"
      closeRow
      # row 4
      printf "${VL} Body unav  : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_body_unav}"
      mvThreeSecond
      printf "Equivocated: ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_equivocated}"
      mvThreeThird
      printf "Vote rate  : ${lv_rate_fmt}%-${three_col_value_width}s${NC}" "${lv_rate}%"
      closeRow
      # row 5
      printf "${VL} Superseded : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_superseded}"
      mvThreeSecond
      printf "No ledger  : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_no_ledger}"
      mvThreeThird
      printf "Txs unav   : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_txs_unav}"
      closeRow
      # row 6
      printf "${VL} Not added  : ${style_values_1}%-${three_col_value_width}s${NC}" "${lv_not_added}"
      mvThreeSecond
      printf "Last vote  : ${lv_last_fmt}%-${three_col_value_width}s${NC}" "${lv_last}"
      mvThreeThird
      printf "               ${NC}"
      closeRow
      if [[ ${lv_coverage} -lt 95 && ${lv_coverage} -gt 0 ]]; then
        printf "${VL} ${style_info}%s${NC}" "Tally covers ${lv_coverage}% of the last 24h (counter started or was down)"
        closeRow
      fi
    fi
PANEL_EOF

# Strip any previous LEIOS_VOTES_PANEL block, then insert before Mithril section.
awk -v fn="$PANEL" '
  BEGIN { while ((getline line < fn) > 0) repl = repl line "\n" }
  /# LEIOS_VOTES_PANEL/ { skip=1; next }
  skip && /^    if \[\[ "\$\{MITHRIL_SIGNER_ENABLED\}" == "Y" \]\]; then/ { skip=0 }
  skip { next }
  /^    if \[\[ "\$\{MITHRIL_SIGNER_ENABLED\}" == "Y" \]\]; then/ && !done {
    printf "%s", repl; done=1
  }
  { print }
' "$GLV" > "${GLV}.new"

bash -n "${GLV}.new" || { echo "patched file failed syntax check, original left alone" >&2; exit 1; }
cp -a "$GLV" "${GLV}.bak-leiosvotes"
chmod --reference="$GLV" "${GLV}.new"
mv "${GLV}.new" "$GLV"
echo "patched: $GLV (backup: ${GLV}.bak-leiosvotes)"
