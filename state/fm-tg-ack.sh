#!/usr/bin/env bash
# THE single acknowledgement chokepoint. Every inbound-message route calls this
# and NO route hand-rolls a "..." of its own.
#
# Why this file exists (captain, 2026-08-23: "STANDARDISE IT RIGHT FUCKING NOW"):
# the ack had been reimplemented inline in four separate places - tg.check.sh,
# fm-tg-drain.py, fm-tg-wait.sh and fm-tg-poll.sh. Each time the dots went
# missing, one more route turned out to be the one that had delivered the
# message, and the fix landed in only that route. Four near-identical copies
# cannot be kept in agreement by discipline; the only durable fix is one
# implementation that every route is forced through.
#
# Contract:
#   fm-tg-ack.sh <update_id>
#   - fires exactly ONE "..." per update_id, ever, whichever route calls first
#   - concurrent callers race safely: mkdir is atomic, so exactly one wins
#   - always exits 0; an ack must never break the delivery path that called it
set -u

FM=${FM_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
uid="${1:-}"
[ -n "$uid" ] || exit 0

# Atomic claim. mkdir succeeds for exactly one caller even under a race, which
# a [ -f ] test followed by a touch does not.
mark="$FM/state/tg-acked"
mkdir -p "$mark" 2>/dev/null || exit 0
mkdir "$mark/$uid" 2>/dev/null || exit 0   # already acked (or lost the race): done

# FM_TG_ACK marks this as an acknowledgement: exempt from content dedupe (every
# "..." is byte-identical by design), and it must not stamp the last-sent clock
# or archive anything, because an ack is not an answer.
# FM_TG_FORCE is required because a route may legitimately be running from a
# worktree cwd; the crew guard exists to stop crewmates ADDRESSING the captain,
# and three dots is not an address. Suppressing dots there is what produced the
# silent-then-delayed behaviour the captain reported.
FM_TG_ACK=1 FM_TG_FORCE=1 timeout 25 "$FM/state/fm-tg-send.sh" "..." \
  >/dev/null 2>&1 || rmdir "$mark/$uid" 2>/dev/null

# Keep the marker dir from growing without bound.
if [ "$(ls -1 "$mark" 2>/dev/null | wc -l)" -gt 500 ]; then
  ls -1t "$mark" 2>/dev/null | tail -n +301 | while IFS= read -r old; do
    rmdir "$mark/$old" 2>/dev/null || true
  done
fi

exit 0
