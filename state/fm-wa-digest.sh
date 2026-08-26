#!/usr/bin/env bash
# Send the captain a crew digest ONLY when something has actually changed.
# Sending the same text on a timer is noise; silence when nothing moved is correct.
FM=${FM_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
SNAP=$FM/state/.wa-digest.last
NOW=$(mktemp)
for m in "$FM"/state/*.meta; do
  [ -f "$m" ] || continue
  id=$(basename "$m" .meta)
  line=$(tail -1 "$FM/state/$id.status" 2>/dev/null | cut -c1-180)
  [ -n "$line" ] && printf '%s: %s\n\n' "$id" "$line" >> "$NOW"
done
if [ ! -s "$NOW" ]; then rm -f "$NOW"; exit 0; fi
if [ -f "$SNAP" ] && cmp -s "$NOW" "$SNAP"; then rm -f "$NOW"; exit 0; fi
# Send via the listener's outbound queue, NOT direct mudslide send: baileys
# allows one live connection per auth folder, so a direct send evicts the
# inbound listener. The listener drains this queue every 2s.
Q=$FM/state/wa-outbox-queue
if [ -d "$Q" ]; then
  printf 'Progress %s:\n\n%s\n' "$(date '+%H:%M')" "$(cat "$NOW")" > "$Q/digest-$(date +%s).txt"
else
  timeout 120 mudslide send 447307587374 "Progress $(date '+%H:%M'):

$(cat "$NOW")" >/dev/null 2>&1
fi
mv "$NOW" "$SNAP"
