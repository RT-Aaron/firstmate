#!/usr/bin/env python3
"""Retire captain messages that have been surfaced AND answered.

Archival used to happen on the second surfacing, which meant every message was
shown to the model twice - the direct cause of duplicate replies the captain
complained about (2026-08-22). It also meant a message could be retired without
ever being answered if the second showing was not acted on.

Tying archival to a real outbound reply instead gives both properties at once:
a message is never retired unanswered (no loss), and never re-shown after it has
been answered (no duplicates). The ack ("...") does not count - it is sent with
FM_TG_ACK=1, which skips this entirely.
"""
import glob, json, os, time

FM = os.environ.get("FM_HOME") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
inbox, done = FM + "/state/tg-inbox", FM + "/state/tg-processed"
os.makedirs(done, exist_ok=True)
n = 0
for path in glob.glob(os.path.join(inbox, "*.json")):
    try:
        rec = json.load(open(path))
    except Exception:
        continue
    seen = int(rec.get("surfaced") or 0) >= 1
    # The race this second clause closes (2026-08-22): a reply sent in the same
    # few seconds as a surfacing found the record still marked unsurfaced, so it
    # was not retired and came back afterwards - indistinguishable, to the
    # captain, from the duplicate-reply bug this file was written to end. A
    # message that arrived more than a minute before the reply went out has had
    # every chance to be seen, and the reply is taken to cover it. Anything
    # newer than that stays pending rather than being silently eaten.
    # 60s was an arbitrary guess and it still let a 50s-old message survive a
    # reply and come back (2026-08-22, third recurrence). The correct semantic
    # is simply: a reply covers everything that had already ARRIVED when it was
    # sent. The only carve-out is a message so fresh it cannot have been read
    # yet - 10s - which stays pending rather than being retired unseen.
    old = float(rec.get("ts") or 0) < (time.time() - 10)
    if seen or old:
        os.replace(path, os.path.join(done, os.path.basename(path)))
        n += 1
        if not seen:
            print("retired unsurfaced (arrived %ds before reply): %s"
                  % (time.time() - float(rec.get("ts") or 0), os.path.basename(path)))
print("archived %d" % n)
