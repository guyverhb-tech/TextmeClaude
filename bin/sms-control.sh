#!/usr/bin/env bash
# Local state for the limit-alert mute. Paired with sms-drain.sh, which owns all
# inbound-SMS parsing.
#
#   sms-control.sh status              # paused or active, until when
#   sms-control.sh check               # exit 0 = allowed, 1 = paused (the hook uses this)
#   sms-control.sh pause 24h           # pause from this machine
#   sms-control.sh unpause
#   sms-control.sh pause-epoch "3h"    # (internal) duration text -> absolute epoch
#   sms-control.sh cancel-scheduled    # (internal) cancel reset SMS queued at Twilio
#
# BY TEXT — handled by sms-drain.sh, which polls every 60s:
#   PAUSE            -> 24h
#   PAUSE 3h | 2d | 1w | a week | the weekend
#   UNPAUSE          (also UNMUTE, GO)
#
# NOT "resume": sms-drain.sh already uses R/RESUME to mean "text me a status
# run". Overloading it would have broken an existing verb.
#
# The mute is a single file, ~/.claude/.sms-pause, holding the epoch it expires
# at. It self-clears when that passes, so a forgotten pause cannot mute you
# permanently.

set -u
CONF="$HOME/.claude/.twilio.env"
STATE="$HOME/.claude/.sms-pause"          # local override: epoch until which paused
CACHE="$HOME/.claude/.sms-pause-cache"    # last parsed remote command
LOG="$HOME/.claude/autonomous/logs/limit-notify.log"

CMD="${1:-status}"; ARG="${2:-}"

# --- duration parsing -------------------------------------------------------
# Accepts 3h, 2d, 1w, 90m, "a week", "a day", bare number = hours.
parse_dur() {
  local s; s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  local n u
  case "$s" in
    *"a week"*|*"one week"*) printf '%s' $((7*86400)); return ;;
    *"a day"*|*"one day"*|*tomorrow*) printf '%s' 86400; return ;;
    *"an hour"*) printf '%s' 3600; return ;;
    *weekend*)   printf '%s' $((2*86400)); return ;;
  esac
  n="$(printf '%s' "$s" | grep -oE '[0-9]+' | head -1)"
  [ -n "$n" ] || { printf '%s' 86400; return; }        # bare "pause" = 24h
  u="$(printf '%s' "$s" | grep -oE '[0-9]+[[:space:]]*(m|min|mins|minutes|h|hr|hrs|hours|d|day|days|w|week|weeks)' \
       | head -1 | grep -oE '[a-z]+$')"
  case "$u" in
    m|min|mins|minutes) printf '%s' $((n*60)) ;;
    d|day|days)         printf '%s' $((n*86400)) ;;
    w|week|weeks)       printf '%s' $((n*604800)) ;;
    *)                  printf '%s' $((n*3600)) ;;      # default unit is hours
  esac
}

now() { printf '%s' "${CLAUDE_LIMIT_NOW:-$(date +%s)}"; }

# Inbound parsing lives in sms-drain.sh — it already polls Twilio, tracks seen
# message SIDs, and replies. Two parsers over one inbox would double-handle every
# text, so this file is now purely local state plus the helpers the drain calls.

# --- resolve effective pause state -----------------------------------------
# Local override wins; otherwise the newest text.
effective() {
  local n; n="$(now)"
  if [ -f "$STATE" ]; then
    local u; u="$(cat "$STATE" 2>/dev/null)"
    case "$u" in ''|*[!0-9]*) u=0 ;; esac
    if [ "$u" -gt "$n" ]; then printf '%s|paused' "$u"; return; fi
    rm -f "$STATE"                                     # expired, self-clearing
  fi
  printf '0|'
}

case "$CMD" in
pause-epoch)
  # Used by sms-drain.sh: turn a texted duration into an absolute epoch.
  printf '%s' "$(( $(now) + $(parse_dur "${ARG:-24h}") ))"
  ;;

cancel-scheduled)
  # A reset SMS queued at Twilio must be cancelled when alerts are paused,
  # otherwise the mute only covers messages not yet created. Prints the count.
  [ -r "$CONF" ] || exit 0
  # shellcheck disable=SC1090
  . "$CONF" 2>/dev/null
  [ -n "${TWILIO_ACCOUNT_SID:-}" ] || exit 0
  BASEURL="${TWILIO_API_BASE:-https://api.twilio.com}/2010-04-01/Accounts/$TWILIO_ACCOUNT_SID"
  SIDS="$(curl -sS --max-time 15 -u "$TWILIO_ACCOUNT_SID:$TWILIO_AUTH_TOKEN" \
          "$BASEURL/Messages.json?PageSize=20" 2>/dev/null \
        | python3 -c "
import json,sys
try: d=json.load(sys.stdin)
except Exception: raise SystemExit
print(' '.join(m['sid'] for m in d.get('messages',[]) if m.get('status')=='scheduled'))" 2>/dev/null)"
  N=0
  for s in $SIDS; do
    curl -sS --max-time 15 -o /dev/null -u "$TWILIO_ACCOUNT_SID:$TWILIO_AUTH_TOKEN" \
      -X POST "$BASEURL/Messages/$s.json" --data-urlencode "Status=canceled" 2>/dev/null && N=$((N+1))
  done
  [ "$N" -gt 0 ] && printf '%s' "$N"
  ;;

check)
  E="$(effective)"; UNTIL="${E%%|*}"
  if [ "${UNTIL:-0}" -gt "$(now)" ]; then
    printf '%s\n' "$(date -r "$UNTIL" '+%a %H:%M')" > "$CACHE" 2>/dev/null
    exit 1        # paused
  fi
  exit 0          # allowed
  ;;

status)
  E="$(effective)"; UNTIL="${E%%|*}"
  if [ "${UNTIL:-0}" -gt "$(now)" ]; then
    echo "alerts: PAUSED until $(date -r "$UNTIL" '+%a %d %b %H:%M %Z')"
    REM=$(( (UNTIL - $(now)) / 3600 ))
    echo "  resumes in ~${REM}h"
    echo "  turn back on: text UNPAUSE to your Twilio number, or: $0 unpause"
  else
    echo "alerts: ACTIVE"
    echo "  to mute: text 'PAUSE 24h' to your Twilio number, or: $0 pause 24h"
  fi
  ;;

pause)
  D="$(parse_dur "${ARG:-24h}")"
  U=$(( $(now) + D ))
  printf '%s' "$U" > "$STATE"
  echo "alerts paused until $(date -r "$U" '+%a %d %b %H:%M %Z')"
  ;;

unpause|resume)
  if [ -f "$STATE" ]; then rm -f "$STATE"; echo "alerts back on."
  else echo "alerts were already active."; fi
  ;;

*) echo "usage: sms-control.sh {status|check|pause <dur>|unpause}" >&2; exit 2 ;;
esac
