#!/usr/bin/env bash
# Send a message to the captain on Telegram.
#   fm-tg-send.sh 'text'                      send text (auto-split if long)
#   fm-tg-send.sh --file <path> ['caption']   send a photo/video/document
#
# TWO BUGS THIS FIXES, both found 2026-08-21 after the captain had to chase
# repeatedly for answers he never received:
#
#   1. SILENT REJECTION. The old version piped curl to /dev/null and echoed
#      "sent" on curl's exit status. curl exits 0 whenever the HTTP request
#      succeeds, INCLUDING when Telegram replies {"ok":false,...}. So a
#      rejected message reported success. Now the response is parsed and a
#      non-ok reply is loud and exits non-zero.
#
#   2. THE 4096 LIMIT. Telegram's sendMessage caps text at 4096 characters and
#      returns "Bad Request: message is too long". Most detailed firstmate
#      answers exceed that, so they were all silently dropped. Text is now
#      split on paragraph, then line, then word boundaries and sent in order.
# ---- FIRSTMATE-ONLY GUARD (added 2026-08-22) ----------------------------
# Crewmates must NEVER address the captain; all crew communication flows
# through firstmate. Several briefs wrongly told crews to call this script
# directly and the captain received messages from crewmates. This refuses
# any call made from inside a crew worktree, so a stray brief cannot do it
# again. Crews report via their state/<id>.status file instead.
# Call log, added 2026-08-23. The captain was getting two replies per question
# and firstmate twice blamed the wrong thing before finding a validation-worktree
# agent could send. Assertions were not good enough; this records EVERY attempt
# with its caller so the question "is something else sending?" is answered by
# evidence rather than by firstmate's opinion.
{
  printf '%s pid=%s ppid=%s cwd=%s outcome=' "$(date -Is)" "$$" "$PPID" "$(pwd -P 2>/dev/null)"
} >> /home/aaron/Github/firstmate/state/.tg-send-calls.log 2>/dev/null

# CONTENT DEDUPE, added 2026-08-23 after four failed diagnoses.
# The captain kept receiving two replies per question. It was not the retry, not
# the "..." ack, and not only the validation-worktree hole. The call log proved
# two sends 8s apart from THIS directory, and only one claude session exists
# here - so the second sender cannot be identified by cwd or by process, which
# is what the previous three guards relied on.
#
# So stop trying to identify the sender and refuse the duplicate instead: if a
# message with the same content was already sent within the window, drop it.
# This holds regardless of which process, session or agent made the call, which
# the identity-based guards did not. Ack ("...") is exempt - it is meant to
# repeat, and it is deduped by its own per-message acked flag.
if [ -z "${FM_TG_ACK:-}" ] && [ "${1:-}" != "--file" ]; then
  _fmtg_seen=/home/aaron/Github/firstmate/state/.tg-sent-hashes
  _fmtg_win=${FM_TG_DEDUPE_SECS:-90}
  _fmtg_h=$(printf '%s' "${1:-}" | sha256sum | cut -c1-32)
  _fmtg_now=$(date +%s)
  if [ -f "$_fmtg_seen" ]; then
    while IFS=' ' read -r _ts _h; do
      [ "$_h" = "$_fmtg_h" ] || continue
      if [ $(( _fmtg_now - _ts )) -lt "$_fmtg_win" ]; then
        echo "DUPLICATE-SUPPRESSED" >> /home/aaron/Github/firstmate/state/.tg-send-calls.log 2>/dev/null
        echo "fm-tg-send: duplicate suppressed (same text sent $(( _fmtg_now - _ts ))s ago)" >&2
        exit 0
      fi
    done < "$_fmtg_seen"
  fi
  printf '%s %s\n' "$_fmtg_now" "$_fmtg_h" >> "$_fmtg_seen"
  tail -n 200 "$_fmtg_seen" > "$_fmtg_seen.tmp" 2>/dev/null && mv "$_fmtg_seen.tmp" "$_fmtg_seen"
fi

if [ -n "${FM_TG_FORCE:-}" ]; then
  :
else
  _fmtg_cwd=$(pwd -P 2>/dev/null || echo "")
  case "$_fmtg_cwd" in
    "$HOME"/.no-mistakes/*|"$HOME"/.treehouse/*)
      echo "REFUSED-crew" >> /home/aaron/Github/firstmate/state/.tg-send-calls.log 2>/dev/null
      echo "fm-tg-send: REFUSED - crewmates must not contact the captain." >&2
      echo "  You are in a crew worktree. Report through your status file:" >&2
      echo "    echo 'done: <one line>' >> /home/aaron/Github/firstmate/state/<your-task-id>.status" >&2
      echo "  firstmate relays everything to the captain." >&2
      exit 3
      ;;
  esac
  # Positive check, added 2026-08-23. The deny-list above missed
  # ~/.no-mistakes/worktrees/* entirely - the validation pipeline runs headless
  # agents there and one of them WAS able to message the captain, which is how
  # he ended up getting two replies to every question. A deny-list only blocks
  # the places you remembered. Only the firstmate home may send.
  case "$_fmtg_cwd" in
    /home/aaron/Github/firstmate|/home/aaron/Github/firstmate/*) : ;;
    *)
      echo "REFUSED-not-home" >> /home/aaron/Github/firstmate/state/.tg-send-calls.log 2>/dev/null
      echo "fm-tg-send: REFUSED - only the firstmate primary may contact the captain." >&2
      echo "  cwd=$_fmtg_cwd is not the firstmate home." >&2
      exit 3
      ;;
  esac
fi
# ------------------------------------------------------------------------

set -u
ENVF=$HOME/.config/fm-telegram.env
[ -f "$ENVF" ] || { echo "no telegram config" >&2; exit 1; }
set -a; . "$ENVF"; set +a
[ -n "${TG_TOKEN:-}" ] && [ -n "${TG_CHAT_ID:-}" ] || { echo "telegram not configured" >&2; exit 1; }
API="https://api.telegram.org/bot$TG_TOKEN"
LIMIT=${FM_TG_LIMIT:-3900}   # under 4096, leaving room for a part marker

# Parse a Telegram reply: silent on ok, loud and non-zero otherwise.
check() {
  python3 -c '
import json, sys
raw = sys.stdin.read()
try:
    d = json.loads(raw)
except Exception:
    sys.stderr.write("telegram: unparseable reply: %s\n" % raw[:200]); sys.exit(1)
if not d.get("ok"):
    sys.stderr.write("telegram REJECTED: %s (%s)\n"
                     % (d.get("description"), d.get("error_code")))
    sys.exit(1)
'
}

if [ "${1:-}" = "--file" ]; then
  f=${2:?path required}; cap=${3:-}
  sz0=$(stat -c %s "$f" 2>/dev/null || echo 0)
  case "${f##*.}" in
    png|jpg|jpeg|webp)
      # Telegram's sendPhoto re-encodes and rejects large or very large-
      # dimensioned images (width+height must be under 10000). A 13696x14048
      # atlas failed outright and a 3MB scaled copy timed out, both reported
      # only as "unparseable reply". Anything over 1MB goes as a DOCUMENT,
      # which preserves the original bytes and has a far higher ceiling.
      if [ "$sz0" -gt 1000000 ]; then
        meth=sendDocument; field=document
      else
        meth=sendPhoto; field=photo
      fi ;;
    mp4|mov|m4v|webm)      meth=sendVideo;    field=video ;;
    gif)                   meth=sendAnimation; field=animation ;;
    mp3|ogg|wav|m4a)       meth=sendAudio;    field=audio ;;
    *)                     meth=sendDocument; field=document ;;
  esac
  sz=$(stat -c %s "$f" 2>/dev/null || echo 0)
  if [ "$sz" -gt 49000000 ]; then
    echo "file is $((sz/1048576))MB, over the 50MB Telegram limit" >&2; exit 1
  fi
  # Scale the timeout with the payload: 180s was not enough for a few MB on
  # this connection and the failure surfaced as an empty, unparseable reply
  # rather than anything actionable.
  tmo=$(( 180 + sz0 / 20000 ))
  [ "$tmo" -gt 900 ] && tmo=900
  resp=$(timeout "$tmo" curl -s --max-time "$tmo" -X POST "$API/$meth" \
      -F "chat_id=$TG_CHAT_ID" -F "$field=@$f" -F "caption=${cap:0:1000}")
  if [ -z "$resp" ]; then
    echo "telegram: no reply after ${tmo}s uploading $((sz0/1048576))MB via $meth - upload timed out" >&2
    exit 1
  fi
  printf '%s' "$resp" | check || exit 1
  if [ -z "${FM_TG_ACK:-}" ]; then
  # A real reply: stamp it, and retire the inbox messages it answers.
  touch /home/aaron/Github/firstmate/state/.tg-last-sent
  python3 /home/aaron/Github/firstmate/state/fm-tg-archive.py 2>/dev/null || true
fi
  echo sent
  exit 0
fi

TEXT=${1:?text required}
# Split into <=LIMIT chunks on the nicest boundary available.
mapfile -d '' -t PARTS < <(FM_TG_TEXT="$TEXT" python3 - "$LIMIT" <<'PY'
import os, sys
limit = int(sys.argv[1])
text = os.environ["FM_TG_TEXT"]
chunks, cur = [], ""
for para in text.split("\n\n"):
    block = para if not cur else cur + "\n\n" + para
    if len(block) <= limit:
        cur = block; continue
    if cur: chunks.append(cur); cur = ""
    while len(para) > limit:
        cut = para.rfind("\n", 0, limit)
        if cut < limit // 2: cut = para.rfind(" ", 0, limit)
        if cut < limit // 2: cut = limit
        chunks.append(para[:cut]); para = para[cut:].lstrip()
    cur = para
if cur: chunks.append(cur)
for i, c in enumerate(chunks):
    tag = "" if len(chunks) == 1 else "(%d/%d)\n" % (i + 1, len(chunks))
    sys.stdout.write(tag + c + "\0")
PY
)
n=${#PARTS[@]}
# Retry a failed part automatically. Transient blips were surfacing as
# "FAILED mid-send" and relying on firstmate NOTICING and re-running the whole
# command by hand - which is the remembering-game the captain asked to be
# engineered out (2026-08-22). Three attempts with a short backoff; only a
# genuine, repeated failure is reported. A Telegram REJECTION (a bad request,
# not a network blip) is not retried, because retrying it cannot help.
# NARROWED 2026-08-23 on the captain's instruction: retry ONLY when the send
# demonstrably never reached Telegram. The previous version retried on ANY
# non-success including an ambiguous timeout - and since Telegram has no
# idempotency key, a retry after a request that actually landed delivers the
# message twice. He was getting doubles routinely, which is not the trade that
# was agreed: that trade assumed duplicates would be rare. Sends are reliable
# now, so the retry was mostly firing on successes.
#
# curl exit 7 (connection refused) and 6 (host not resolved) mean the request
# provably never left. Those retry. A timeout (28/124) is ambiguous - the
# request may have been delivered and only the reply lost - so it does NOT
# retry, and is reported instead. Losing a rare message to an honest error the
# captain can see beats silently sending everything twice.
send_part() {
  local body=$1 attempt=1 resp rc curlrc
  while [ "$attempt" -le 3 ]; do
    resp=$(timeout 60 curl -s -X POST "$API/sendMessage" -d "chat_id=$TG_CHAT_ID" \
        --data-urlencode "text=$body")
    curlrc=$?
    if [ -n "$resp" ]; then
      printf '%s' "$resp" | check && return 0
      rc=$?
      return "$rc"                      # got a reply: rejected or unparseable, never retry
    fi
    case "$curlrc" in
      6|7) : ;;                          # provably never sent - safe to retry
      *) echo "telegram: no reply (curl rc=$curlrc) - NOT retrying, it may have been delivered" >&2
         return 1 ;;
    esac
    [ "$attempt" -lt 3 ] && { echo "telegram: connection failed, retrying" >&2; sleep 2; }
    attempt=$((attempt + 1))
  done
  return 1
}
for p in "${PARTS[@]}"; do
  [ -n "$p" ] || continue
  send_part "$p" || { echo "FAILED mid-send after 3 attempts" >&2; exit 1; }
done
if [ -z "${FM_TG_ACK:-}" ]; then
  # A real reply: stamp it, and retire the inbox messages it answers.
  touch /home/aaron/Github/firstmate/state/.tg-last-sent
  python3 /home/aaron/Github/firstmate/state/fm-tg-archive.py 2>/dev/null || true
fi
echo "sent ($n part(s))"
