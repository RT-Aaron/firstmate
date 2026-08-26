#!/usr/bin/env bash
# Send the captain a crew digest on Telegram, ONLY when something changed.
# Sending the same text on a timer is noise; silence when nothing moved is right.
set -u
FM=${FM_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
SNAP=$FM/state/.tg-digest.last
NOW=$(mktemp)
for m in "$FM"/state/*.meta; do
  [ -f "$m" ] || continue
  id=$(basename "$m" .meta)
  line=$(tail -1 "$FM/state/$id.status" 2>/dev/null | cut -c1-180)
  [ -n "$line" ] && printf '%s: %s\n\n' "$id" "$line" >> "$NOW"
done
if [ ! -s "$NOW" ]; then rm -f "$NOW"; exit 0; fi
if [ -f "$SNAP" ] && cmp -s "$NOW" "$SNAP"; then rm -f "$NOW"; exit 0; fi
"$FM/state/fm-tg-send.sh" "Progress $(date '+%H:%M'):

$(cat "$NOW")" >/dev/null 2>&1
mv "$NOW" "$SNAP"
