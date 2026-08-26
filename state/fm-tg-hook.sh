#!/usr/bin/env bash
# Stop-hook wrapper. Two jobs, in this order:
#   1. Surface every pending captain message (state/fm-tg-drain.py).
#   2. Only if none were pending, long-poll for a new one.
# Exit 2 = blocking error, which wakes the model. Exit 0 = nothing to say.
#
# Both halves exist because of real losses on 2026-08-21: messages the watcher
# fetched mid-turn were skipped for ever by the waiter, and messages archived on
# first print vanished when the wake did not reach the model. See
# fm-tg-drain.py for the surface-twice rule.
# Only the firstmate PRIMARY handles the captain's Telegram. These hooks are
# registered globally in ~/.claude/settings.json, so without this every crew
# session ran them too - draining his inbox into a crew, answering him directly, and
# racing other sessions for the same message.
FM=${FM_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
$FM/state/fm-tg-isfirstmate.sh || exit 0

set -u
IN="$FM/state/tg-inbox"
DONE="$FM/state/tg-processed"
mkdir -p "$IN" "$DONE"

if pending=$(python3 "$FM/state/fm-tg-drain.py" "$IN" "$DONE"); then
  printf '%s\n' "$pending" >&2
  exit 2
fi

out=$(FM_TG_WAIT_MAX=${FM_TG_HOOK_MAX:-1800} "$FM/state/fm-tg-wait.sh" 2>/dev/null)
case "$out" in
  *CAPTAIN:*)
    echo "$out" >&2
    # DELIBERATELY NOT marking these as surfaced. An earlier version called
    # fm-tg-mark.py here to avoid a third showing, but that assumed the waiter's
    # own print actually reached the model. When it did not, the message was
    # already counted once and the next drain retired it - so three of the
    # captain's messages were archived on 2026-08-21 without ever being seen.
    # Seeing a message an extra time is a trivial cost; losing one is not.
    # Only the DRAIN may count a showing, because the drain's output is what
    # wakes the model and is therefore the only showing we can prove happened.
    exit 2
    ;;
esac
exit 0
