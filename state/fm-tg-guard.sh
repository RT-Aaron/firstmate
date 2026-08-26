#!/usr/bin/env bash
# Refuse to end a turn that surfaced a captain message without sending a reply.
#
# The captain reads Telegram, not the terminal. On 2026-08-22 firstmate began
# treating repeat surfacings as "already answered" and replied in the terminal
# only, so several full answers never reached him and he saw silence. His
# instruction: "make it a system setup.. not a remembering game ffs".
#
# So this is mechanical. Every outbound send stamps state/.tg-last-sent. Every
# surfaced inbound stamps state/.tg-last-surfaced. If a message was surfaced
# more recently than the last reply was SENT, this exits 2 and the turn does
# not end quietly - it comes back with the reminder attached.
# Only the firstmate PRIMARY handles the captain's Telegram. These hooks are
# registered globally in ~/.claude/settings.json, so without this every crew
# session ran them too - draining his inbox into a crew, answering him directly, and
# racing other sessions for the same message.
/home/aaron/Github/firstmate/state/fm-tg-isfirstmate.sh || exit 0

set -u
FM=/home/aaron/Github/firstmate
SENT="$FM/state/.tg-last-sent"
SURF="$FM/state/.tg-last-surfaced"

[ -f "$SURF" ] || exit 0
s=$(stat -c %Y "$SURF" 2>/dev/null || echo 0)
r=$(stat -c %Y "$SENT" 2>/dev/null || echo 0)

if [ "$s" -gt "$r" ]; then
  cat >&2 <<'MSG'
UNANSWERED CAPTAIN MESSAGE — you surfaced a message from the captain and have
not sent a reply to Telegram since. He reads Telegram, not this terminal; an
answer written here did not reach him.

Send it now:  /home/aaron/Github/firstmate/state/fm-tg-send.sh 'your answer'

If it repeats a question you already answered, SEND IT ANYWAY and say it may be
a duplicate. A duplicate costs him nothing; silence costs him the answer.
MSG
  exit 2
fi
exit 0
