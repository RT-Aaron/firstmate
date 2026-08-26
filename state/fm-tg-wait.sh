#!/usr/bin/env bash
# Block until the captain sends a Telegram message, then print it and exit.
# Run as a harness-tracked background task: its completion IS the ping.
set -u
ENVF=$HOME/.config/fm-telegram.env
FM=${FM_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
[ -f "$ENVF" ] || exit 0
set -a; . "$ENVF"; set +a
[ -n "${TG_TOKEN:-}" ] || exit 0

IN=$FM/state/tg-inbox
OFF=$FM/state/.tg-offset
mkdir -p "$IN"
MAX=${FM_TG_WAIT_MAX:-3600}    # give up after this long so the task never hangs forever

# SINGLETON. Every turn-end starts one of these and nothing ever reaped them,
# so they piled up: on 2026-08-26 three were alive at once from three
# consecutive turns of ONE session, each respawning the listener every 2s and
# each racing to drain the same inbox. Whichever won marked the message read,
# so the others surfaced nothing - the captain's "intermittent silence" again,
# from the waiter side this time. Newest wait wins: it supersedes any older one
# so the live turn is always the one that gets woken.
WAITLOCK=$FM/state/.tg-wait.owner
mkdir -p "$FM/state"
if [ -f "$WAITLOCK" ]; then
  old=$(cat "$WAITLOCK" 2>/dev/null || echo "")
  if [ -n "$old" ] && [ "$old" != "$$" ] && kill -0 "$old" 2>/dev/null; then
    kill "$old" 2>/dev/null
  fi
fi
echo $$ > "$WAITLOCK"
trap '[ "$(cat "$WAITLOCK" 2>/dev/null)" = "$$" ] && rm -f "$WAITLOCK"; exit 0' INT TERM
trap '[ "$(cat "$WAITLOCK" 2>/dev/null)" = "$$" ] && rm -f "$WAITLOCK"' EXIT
start=$(date +%s)

while :; do
  now=$(date +%s)
  [ $(( now - start )) -ge "$MAX" ] && { echo "telegram: no message in ${MAX}s (re-arm)"; exit 0; }

  # THE RACE THIS FIXES (2026-08-22, the captain's fourth report of silence).
  # Two things poll Telegram: this waiter, and the watcher's own tg.check.sh ->
  # fm-tg-poll.sh. Telegram hands an update to WHICHEVER ASKS FIRST. When the
  # poll shim wins, it files the message in state/tg-inbox and this waiter -
  # the only one that can WAKE the model - keeps blocking for up to MAX seconds
  # waiting for something that has already been taken. The captain's message
  # then sits unread until this loop times out, which is why the silence was
  # intermittent rather than total.
  # So: check the inbox every pass, not just the network.
  # Delegate to the drain so the inbox check MARKS and ARCHIVES what it prints.
  # Without this the waiter reprinted the same message on every pass for ever -
  # the loop introduced by the race fix on 2026-08-22, seen live when "What is
  # an epoch??" surfaced nine times. The drain counts surfacings and retires a
  # message after two, which is the guarantee we actually want.
  if out=$(python3 "$FM/state/fm-tg-drain.py" "$IN" "$FM/state/tg-processed"); then
    printf '%s\n' "$out"
    exit 0
  fi

  # NO FETCH HERE. The listener owns the cursor; this loop only waits for an
  # inbox file to appear (the drain check above). Racing the listener for the
  # same message is what used to make the dots fire or not at random.
  setsid "$FM/state/fm-tg-listen.sh" >/dev/null 2>&1 < /dev/null &
  sleep 2
done
