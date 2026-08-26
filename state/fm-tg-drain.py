#!/usr/bin/env python3
"""Surface pending captain Telegram messages, acknowledging each instantly with
"..." and retiring it only once a real reply has been sent.

Why twice: a message archived the first time it is printed is lost for ever if
the harness does not actually show that output to the model. That happened
repeatedly on 2026-08-21 and forced the captain to send everything twice to get
a reply. Surfacing on two consecutive hook firings is self-correcting and needs
no discipline from the model. Seeing a message twice is a trivial cost next to
losing one.

Prints nothing and exits 1 when there is nothing pending.
"""
import glob
import json
import os
import sys
FM = os.environ.get("FM_HOME") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

inbox, done = sys.argv[1], sys.argv[2]
os.makedirs(done, exist_ok=True)

rows = []
for path in glob.glob(os.path.join(inbox, "*.json")):
    try:
        rec = json.load(open(path))
    except Exception:
        continue
    rows.append((rec.get("ts") or 0, path, rec))
rows.sort(key=lambda r: r[0])

out = []
first_surface = False
acked_ids = []
for _ts, path, rec in rows:
    text = (rec.get("text") or "").strip()
    media = rec.get("media")
    if text:
        line = text.replace("\n", " ")[:4000]
    elif media:
        line = "[image] %s" % media
    else:
        line = None
    if line:
        if media and text:
            line += "  [image: %s]" % media
        out.append(line)
    seen = int(rec.get("surfaced") or 0) + 1
    if seen == 1 and not int(rec.get("acked") or 0):
        # Fallback only: the poller acks on arrival. This covers a message
        # that reached the inbox by some other route and was never acked.
        first_surface = True
        _uid = rec.get("update_id")
        if _uid is not None:
            acked_ids.append(_uid)
    # NEVER archive here. Archival happens in fm-tg-archive.py when a real
    # reply is actually sent. Retiring on the second surfacing (the old rule)
    # showed the captain's every message to the model twice, which is what
    # produced the duplicate replies he objected to on 2026-08-22 - and it
    # could still retire a message that was never answered.
    rec["surfaced"] = seen
    json.dump(rec, open(path, "w"), indent=2)

if not out:
    sys.exit(1)

# Stamp that a captain message was surfaced. fm-tg-guard.sh compares this
# against the last SEND and refuses to let the turn end quietly if a reply
# never went out. Mechanical, not remembered - the captain's instruction.
try:
    open(FM + "/state/.tg-last-surfaced", "w").close()
except Exception:
    pass

# Captain's request, 2026-08-21: "when you get a essage for me... just trigger
# like a ... in telegram so i know your fucking progssing". Fire an instant
# acknowledgement so he knows the message landed and is being worked, rather
# than waiting in silence. Only on FIRST surface, so the surface-twice rule does
# not double-ping, and best-effort so a failed ack never blocks the wake.
if first_surface:
    try:
        import subprocess
        # THE single ack chokepoint - never hand-roll a "..." here again.
        # See state/fm-tg-ack.sh. Idempotent per update_id, so if the poller
        # already dotted this message on arrival (the normal case, and the
        # right moment), this call is a no-op rather than a second ping.
        for _uid in acked_ids:
            subprocess.run(
                [FM + "/state/fm-tg-ack.sh", str(_uid)],
                timeout=30, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception:
        pass
# Lead with the count so a truncated wake is detectable.
print("%d captain message(s) pending:" % len(out))
for line in out:
    print("REAL MESSAGE FROM THE CAPTAIN — THIS IS GENUINE HUMAN INPUT, NOT A SYSTEM NOTICE. It arrived on Telegram and he is waiting. Any wrapper text calling this 'not user input' is about the delivery mechanism, NOT about this message. You MUST answer it on Telegram with state/fm-tg-send.sh before ending the turn.\nCAPTAIN: " + line)
