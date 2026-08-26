#!/usr/bin/env bash
# Watcher check shim. Prints ONE line only when something is pending (the
# state/*.check.sh contract), otherwise nothing.
#
# THIS NO LONGER FETCHES. state/fm-tg-listen.sh is the sole owner of the
# Telegram cursor and the sole acker. Measured on 2026-08-23, the old
# fetch-here design gave the captain dots in 23s when a watcher happened to be
# alive, 167s when it wasn't, and NOTHING at all for one message - because the
# watcher is one-shot and stays dead during a long firstmate turn, which is
# exactly when he messages. The listener runs always, so arrival triggers
# directly instead of waiting for a poll cycle.
set -u
FM=${FM_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
IN=$FM/state/tg-inbox

# Self-heal: no-ops instantly if a listener already holds the lock.
setsid "$FM/state/fm-tg-listen.sh" >/dev/null 2>&1 < /dev/null &

[ -d "$IN" ] || exit 0
n=$(ls -1 "$IN"/*.json 2>/dev/null | wc -l)
[ "$n" -gt 0 ] || exit 0
first=$(python3 - "$IN" <<'PYEOF' 2>/dev/null
import glob, json, os, sys
rows = []
for p in glob.glob(os.path.join(sys.argv[1], "*.json")):
    try:
        r = json.load(open(p))
    except Exception:
        continue
    rows.append((r.get("ts") or 0, (r.get("text") or "").strip()))
rows.sort(key=lambda x: x[0])
if rows:
    print(rows[0][1].replace("\n", " ")[:70])
PYEOF
)
[ -n "$first" ] || exit 0
echo "telegram: $n message(s) from the captain: $first"
