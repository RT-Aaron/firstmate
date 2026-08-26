#!/usr/bin/env bash
# Keeps the watcher alive AND blocks until firstmate is genuinely needed.
#
# Why this exists: bin/fm-watch-arm.sh FORKS the watcher and returns immediately,
# so the harness background task completes at once and nothing notifies firstmate
# when a wake lands. The watcher itself also died repeatedly on 2026-08-25/26,
# leaving the captain messaging into silence and walking to the machine.
#
# 2026-08-26 fix: the previous version exited on ANY non-empty wake queue, so
# routine crew noise (turn-ended, a crew going quiet) killed it every few minutes.
# Once dead, a Telegram message sat unseen until firstmate happened to re-arm.
# That was the real cause of the captain talking into silence.
#
# Now:
#   1. a Telegram message ALWAYS wakes immediately (captain is waiting)
#   2. wake-queue entries wake ONLY if captain-relevant; routine noise is left
#      queued (never dropped - firstmate drains it) but does not end the block
#   3. the watcher is restarted whenever its beacon goes stale (self-heal)
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

BEACON=state/.last-watcher-beat
QUEUE=state/.wake-queue
SEEN=state/.wake-supervisor-seen
STALE=${FM_SUP_STALE:-180}
# Anything here means a human decision, a finish, or a failure - worth waking for.
ACTIONABLE='needs-decision|blocked:|failed:|done:|PR ready|checks green|ready in branch|merged|x-mention|x-mode-error|error:'

tg_pending() { find state/tg-inbox -type f -name '*.json' 2>/dev/null | head -1; }

while :; do
  # 1. self-heal the watcher
  age=$(( $(date +%s) - $(stat -c %Y "$BEACON" 2>/dev/null || echo 0) ))
  if [ "$age" -gt "$STALE" ]; then
    bin/fm-watch-arm.sh --restart >/dev/null 2>&1 || bin/fm-watch-arm.sh >/dev/null 2>&1
    echo "watcher was stale (${age}s) - restarted"
  fi

  # 2. the captain always wins
  if [ -n "$(tg_pending)" ]; then
    echo "WAKE: captain message"
    find state/tg-inbox -type f -name '*.json' 2>/dev/null | head -3 | while read -r f; do
      python3 -c "import json,sys;print('CAPTAIN:',(json.load(open(sys.argv[1])).get('text') or '')[:400])" "$f" 2>/dev/null
    done
    exit 0
  fi

  # 3. wake-queue: only genuinely actionable lines end the block
  if [ -s "$QUEUE" ]; then
    total=$(wc -l < "$QUEUE" 2>/dev/null || echo 0)
    seen=$(cat "$SEEN" 2>/dev/null || echo 0)
    case "$seen" in ''|*[!0-9]*) seen=0 ;; esac
    # queue was drained and refilled - re-examine from the top
    [ "$total" -lt "$seen" ] && seen=0
    if [ "$total" -gt "$seen" ]; then
      new=$(tail -n +$((seen + 1)) "$QUEUE" 2>/dev/null)
      echo "$total" > "$SEEN"
      hit=$(printf '%s\n' "$new" | grep -iE "$ACTIONABLE" | head -3)
      if [ -n "$hit" ]; then
        echo "WAKE: actionable"
        printf '%s\n' "$hit" | cut -c1-200
        exit 0
      fi
    fi
  fi

  sleep 8
done
