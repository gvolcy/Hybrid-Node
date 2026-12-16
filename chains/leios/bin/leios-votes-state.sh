#!/usr/bin/env bash
# Tallies Leios votes from journalctl (bare-metal) into leios-votes.state.
# For k3s BPs prefer leios-vote-summary (reads node-forge.jsonl).
#
# Cron example:
#   */5 * * * * root CNODE_HOME=/opt/cardano/cnode /usr/local/bin/leios-votes-state.sh
set -euo pipefail

CNODE_HOME="${CNODE_HOME:-/opt/cardano/cnode}"
UNIT="${CNODE_UNIT:-cnode.service}"
DIR="${LEIOS_VOTES_DIR:-${CNODE_HOME}/logs/leios-votes}"
STATE="${CNODE_HOME}/logs/leios-votes.state"
RUNS="$DIR/runs.csv"
CURSOR="$DIR/journal.cursor"

mkdir -p "$DIR"
now=$(date -u +%s)
since=()
[ -f "$CURSOR" ] || since=(--since "-5min")

read -r v n t tip ann sup cmte body eq nac ebi nledg txs nadd unk oth last < <(
  journalctl -u "$UNIT" --cursor-file="$CURSOR" "${since[@]}" -o cat --no-pager 2>/dev/null \
  | grep -E '"kind":"(Leios)?(Voted|NotVoted|VoteTooLate)"' \
  | awk '
      match($0, /"at":"[0-9-]+T[0-9:]+/) { ts = substr($0, RSTART + 6, 19) }
      /"kind":"(Leios)?Voted"/ { v++; if (ts > last) last = ts; next }
      /"kind":"(Leios)?VoteTooLate"/ || (/"kind":"NotVoted"/ && /"reason":"TooLate/) { t++; n++; next }
      {
        n++
        if      (/TipDoesNotAnnounce|chainTipDoesNotAnnounce/) tip++
        else if (/AnnouncedLate|announcedLate/)               ann++
        else if (/Superseded|superseded/)                     sup++
        else if (/NotOnCommittee|NotSeated|not_seated/)       cmte++
        else if (/BodyUnavailable|BodyUnav/)                  body++
        else if (/[Ee]quivocat/)                              eq++
        else if (/NotAccept|Rejected/)                        nac++
        else if (/EbInvalid|InvalidEb|EBInvalid/)             ebi++
        else if (/NoLedger|LedgerUnavailable/)                nledg++
        else if (/TxsUnavailable|TxsUnav/)                    txs++
        else if (/NotAdded|NotInserted/)                      nadd++
        else if (/Unknown/)                                   unk++
        else                                                  oth++
      }
      END {
        printf "%d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %s\n",
          v,n,t,tip,ann,sup,cmte,body,eq,nac,ebi,nledg,txs,nadd,unk,oth,
          (last == "" ? "-" : last)
      }'
)
echo "$now,$v,$n,$t,$tip,$ann,$sup,$cmte,$body,$eq,$nac,$ebi,$nledg,$txs,$nadd,$unk,$oth" >> "$RUNS"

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
  {
    v+=$2; n+=$3; t+=$4; tip+=$5; ann+=$6; sup+=$7
    cmte+=$8; body+=$9; eq+=$10; nac+=$11; ebi+=$12
    nledg+=$13; txs+=$14; nadd+=$15; unk+=$16; oth+=$17
  }
  END {
    cov = int((now - first + 300) * 100 / 86400); if (cov > 100) cov = 100
    printf "voted=%d\nnot_voted=%d\ntoo_late=%d\ntip_not_announce=%d\n", v, n, t, tip
    printf "ann_late=%d\nsuperseded=%d\nnot_on_cmte=%d\nbody_unav=%d\n", ann, sup, cmte, body
    printf "equivocated=%d\nnot_accept=%d\neb_invalid=%d\nno_ledger=%d\n", eq, nac, ebi, nledg
    printf "txs_unav=%d\nnot_added=%d\nunknown=%d\nother=%d\n", txs, nadd, unk, oth
    printf "coverage=%d\nlast_vote=%d\nupdated=%d\n", cov, lv, now
  }' "$RUNS" > "$STATE.tmp"
chmod 644 "$STATE.tmp"
mv "$STATE.tmp" "$STATE"
