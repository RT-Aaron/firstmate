#!/usr/bin/env bash
# THE single always-on Telegram listener. Sole owner of the getUpdates cursor.
#
# Why this exists (captain, 2026-08-23, after repeatedly getting no "..."):
# THREE things used to fetch the captain's messages independently - the
# watcher's check shim, the turn-end long-poll, and the drain fallback - and
# they all advanced the SAME Telegram offset. Whichever one happened to grab a
# message consumed it; the others then saw nothing. So whether the captain got
# his dots depended on which racer won, and worse, the check shim only exists
# while a watcher happens to be alive - during a long firstmate turn nothing
# was listening at all. That is a structural fault, not a bug to patch: it
# cannot be fixed by making each racer smarter.
#
# The fix: exactly ONE process ever calls getUpdates. It runs always, not only
# between turns, long-polls so it wakes the instant a message lands, fires the
# dots immediately, and writes the message to the inbox. Every other component
# READS THE INBOX and never touches the network.
#
# Run it detached; it never exits on its own.
set -u

FM=${FM_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
ENVF=$HOME/.config/fm-telegram.env
IN=$FM/state/tg-inbox
OFF=$FM/state/.tg-offset
LOCK=$FM/state/.tg-listen.lock
BEAT=$FM/state/.tg-listen-beat

[ -f "$ENVF" ] || exit 0
set -a; . "$ENVF"; set +a
[ -n "${TG_TOKEN:-}" ] || exit 0

mkdir -p "$IN"

# Singleton. mkdir alone is NOT enough, and assuming it was cost us the very
# fault this file exists to prevent - two listeners racing the getUpdates
# cursor (fixed 2026-08-26). Three separate holes were open:
#
#  1. THE START WINDOW. Between `mkdir "$LOCK"` succeeding and the pid being
#     written, the lock existed with no pid in it. A second spawn read that
#     empty pid, concluded "stale", rmdir'd the live starter's lock and took
#     its own - and BOTH then fell into the poll loop. fm-tg-wait.sh respawns
#     us every 2s, so this was rolled 900 times per idle turn. A pid-less lock
#     is now read as "a listener is still starting", not as debris, and is only
#     reclaimable once it is old enough to be a genuine crash mid-start.
#  2. PID REUSE. `kill -0` only asks whether SOME process holds that number,
#     and Linux recycles them. An unrelated process inheriting a dead
#     listener's pid made the lock look healthy for ever, so no listener ever
#     started and the captain's messages silently stopped. Liveness now demands
#     a fresh heartbeat as well as the pid.
#  3. THE HEARTBEAT WAS WRITE-ONLY. $BEAT was touched every pass and read by
#     nothing in the entire repo, so a listener wedged in curl was
#     indistinguishable from a healthy one. It is now the liveness signal.
LOCK_START_GRACE=30    # a pid-less lock younger than this is a starting listener
LOCK_BEAT_STALE=120    # loop touches $BEAT each pass; curl caps at 40s

lock_is_live() {
  local prev age
  prev=$(cat "$LOCK/pid" 2>/dev/null || echo "")
  if [ -z "$prev" ]; then
    age=$(( $(date +%s) - $(stat -c %Y "$LOCK" 2>/dev/null || echo 0) ))
    [ "$age" -lt "$LOCK_START_GRACE" ]
    return
  fi
  kill -0 "$prev" 2>/dev/null || return 1
  if [ -f "$BEAT" ]; then
    age=$(( $(date +%s) - $(stat -c %Y "$BEAT" 2>/dev/null || echo 0) ))
    [ "$age" -lt "$LOCK_BEAT_STALE" ]
    return
  fi
  return 0
}

if ! mkdir "$LOCK" 2>/dev/null; then
  if lock_is_live; then
    echo "listener: healthy pid=$(cat "$LOCK/pid" 2>/dev/null || echo starting)"
    exit 0
  fi
  rm -f "$LOCK/pid" 2>/dev/null; rmdir "$LOCK" 2>/dev/null
  mkdir "$LOCK" 2>/dev/null || { echo "listener: lost race"; exit 0; }
fi
echo $$ > "$LOCK/pid"
touch "$BEAT" 2>/dev/null   # stamp NOW, or our own liveness test sees us as dead
# Ownership-checked teardown. The old trap removed the lock unconditionally, so
# a duplicate listener exiting deleted the LIVE listener's lock, the next spawn
# started a third, and the fault compounded instead of settling.
# Release ONLY if we still own the lock. The old trap removed it
# unconditionally, so a duplicate exiting deleted the LIVE listener's lock.
release_lock() {
  [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ] || return 0
  rm -f "$LOCK/pid" 2>/dev/null; rmdir "$LOCK" 2>/dev/null
}
# INT/TERM MUST exit. The old trap listed them alongside EXIT with no `exit`,
# so SIGTERM made the listener drop its lock and then CARRY ON POLLING - the
# next spawn found no lock, started a second listener, and the two raced the
# cursor. Observed live 2026-08-26: `kill <listener>` reliably produced exactly
# this. That, not the mkdir window, is the likely everyday source of duplicates.
trap 'release_lock' EXIT
trap 'release_lock; exit 0' INT TERM

echo "listener: started pid=$$"

while :; do
  touch "$BEAT" 2>/dev/null
  offset=$(cat "$OFF" 2>/dev/null || echo 0)
  # timeout=25 is a LONG poll: Telegram holds the connection open and returns
  # the instant a message arrives. This is the trigger - not a timer.
  resp=$(curl -s --max-time 40 \
      "https://api.telegram.org/bot$TG_TOKEN/getUpdates?offset=$offset&timeout=25" 2>/dev/null)
  [ -n "$resp" ] || { sleep 1; continue; }

  printf '%s' "$resp" | IN="$IN" OFF="$OFF" FM="$FM" python3 -c '
import json, os, subprocess, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if not d.get("ok"):
    sys.exit(0)
res = d.get("result") or []
if not res:
    sys.exit(0)
inbox = os.environ["IN"]; offf = os.environ["OFF"]
last = None
for u in res:
    last = u.get("update_id")
    m = u.get("message") or u.get("edited_message") or {}
    text = (m.get("text") or m.get("caption") or "").strip()
    if not text:
        continue
    uid = u.get("update_id")
    p = os.path.join(inbox, "%s.json" % uid)
    if os.path.exists(p):
        continue
    rec = {"update_id": uid,
           "chat_id": (m.get("chat") or {}).get("id"),
           "ts": m.get("date"), "text": text, "acked": 1}
    # Dots FIRST, before anything else can fail. Arrival is the only correct
    # moment - the captain gets acknowledgement while the answer is still being
    # written, not stapled to the front of a late reply.
    try:
        subprocess.run(
            [os.environ["FM"] + "/state/fm-tg-ack.sh", str(uid)],
            timeout=30, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception:
        rec.pop("acked", None)
    with open(p, "w") as fh:
        json.dump(rec, fh, indent=2)
if last is not None:
    with open(offf, "w") as fh:
        fh.write(str(last + 1))
' 2>/dev/null
done
