#!/usr/bin/env bash
# StopFailure (matcher: rate_limit)  —  USER LEVEL
#
# The one notification Claude Code cannot send you itself: when you're rate
# limited, the model isn't running, so nothing inside a session can tell you
# when you'll be able to work again.
#
# This is a plain shell hook, so it still runs. It sends two SMS via Twilio's
# REST API directly — no model, no tokens, works while limited:
#
#   1. NOW      — "limit hit, resets ~HH:MM", so you can plan
#   2. AT RESET — "you're back", scheduled server-side by Twilio so it arrives
#                 even with the laptop shut, which is the whole point
#
# Credentials live in ~/.claude/.twilio.env (chmod 600, never in a repo).
# Without it the hook logs locally and exits quietly — it must never be the
# reason a session errors.
#
# StopFailure output and exit code are ignored by Claude Code, so this can only
# ever be additive.

set -u
CONF="$HOME/.claude/.twilio.env"
STATE="$HOME/.claude/.limit-state"
LOG="$HOME/.claude/autonomous/logs/limit-notify.log"
mkdir -p "$(dirname "$LOG")" 2>/dev/null

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/json.sh
. "$DIR/lib/json.sh" 2>/dev/null || exit 0

# Manual mode: paste the banner Claude Code printed and arm the SMS yourself.
# Exists because a *session* limit may not surface as a StopFailure at all, and
# a notifier you can't trigger by hand is one you can't fall back on.
#   limit-notify.sh --text "You've hit your session limit · resets 11:40am (Europe/London)"
#   limit-notify.sh --dry-run --text "...says 11:40am..."   # parse + creds check, no send
TEXT=""; SID="manual"; CWD="$PWD"; DRY=0; MANUAL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --text)    TEXT="$2"; MANUAL=1; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    *) shift ;;
  esac
done

if [ "$MANUAL" = 0 ]; then
  INPUT="$(cat)"
  ERR="$(jin "$INPUT" error)"
  MSG="$(jin "$INPUT" last_assistant_message)"
  DETAILS="$(jin "$INPUT" error_details)"
  SID="$(jin "$INPUT" session_id)"
  CWD="$(jin "$INPUT" cwd)"
  TEXT="$MSG $DETAILS"
  # Trigger on the documented error type OR on text that says a limit was hit.
  # Claude Code renders subscription caps as "You've hit your session limit",
  # which may not be classified as `rate_limit`; matching text too means a
  # reclassification can't silently disable this.
  case "$ERR" in
    rate_limit) ;;
    *) printf '%s' "$TEXT" | grep -qiE "(session|usage|rate) limit|limit reached|hit your .* limit" || exit 0 ;;
  esac
fi
[ -n "$TEXT" ] || exit 0

log() { printf '%s | %s\n' "$(date '+%F %T')" "$1" >> "$LOG"; }

# --- Work out when it resets ----------------------------------------------
# Claude Code's wording has changed before and will again, so try several
# shapes and be honest in the message about which one hit. An SMS asserting a
# precise time that was actually a guess is worse than one that says "~".
RESET_EPOCH=""; PRECISION="estimated"
NOW="${CLAUDE_LIMIT_NOW:-$(date +%s)}"   # overridable for testing

# ISO-8601 anywhere in the text
ISO="$(printf '%s' "$TEXT" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}' | head -1)"
if [ -n "$ISO" ]; then
  RESET_EPOCH="$(date -j -f '%Y-%m-%d %H:%M' "$(printf '%s' "$ISO" | tr 'T' ' ')" +%s 2>/dev/null)"
  [ -n "$RESET_EPOCH" ] && PRECISION="exact"
fi

# "in 4 hours" / "try again in 25 minutes"
if [ -z "$RESET_EPOCH" ]; then
  REL="$(printf '%s' "$TEXT" | grep -oiE 'in[[:space:]]+[0-9]+[[:space:]]*(hour|hr|minute|min)' | head -1)"
  if [ -n "$REL" ]; then
    N="$(printf '%s' "$REL" | grep -oE '[0-9]+' | head -1)"
    case "$REL" in *hour*|*hr*) RESET_EPOCH=$((NOW + N*3600)) ;; *) RESET_EPOCH=$((NOW + N*60)) ;; esac
    PRECISION="exact"
  fi
fi

# The real message is: "You've hit your session limit · resets 11:40am (Europe/London)"
# It states a timezone, and assuming local silently costs hours when they differ.
MSG_TZ="$(printf '%s' "$TEXT" | grep -oE '\([A-Za-z]+/[A-Za-z_]+\)' | head -1 | tr -d '()')"

# "resets 11:40am (Europe/London)" / "resets at 3pm" / "resets at 15:00"
if [ -z "$RESET_EPOCH" ]; then
  CLOCK="$(printf '%s' "$TEXT" | grep -oiE 'reset[s]?[^0-9]{0,20}([0-9]{1,2})(:[0-9]{2})?[[:space:]]*(am|pm)?' | head -1)"
  # "resets in 5 minutes" must not be read as 05:00 — a bare number trailed by a
  # unit word is a duration. The relative branch above already handled it.
  printf '%s' "$TEXT" | grep -qiE '[0-9]+[[:space:]]*(hour|hr|minute|min|sec)' && CLOCK=""
  if [ -n "$CLOCK" ]; then
    H="$(printf '%s' "$CLOCK" | grep -oE '[0-9]{1,2}(:[0-9]{2})?' | head -1)"
    AMPM="$(printf '%s' "$CLOCK" | grep -oiE '(am|pm)' | head -1 | tr '[:upper:]' '[:lower:]')"
    HH="${H%%:*}"; MM="${H#*:}"; [ "$MM" = "$H" ] && MM=00
    case "$AMPM" in
      pm) [ "$HH" -lt 12 ] && HH=$((HH+12)) ;;
      am) [ "$HH" = 12 ] && HH=0 ;;
    esac
    WALL="$(printf '%02d:%02d' "$HH" "$MM")"
    if [ -n "$MSG_TZ" ]; then
      # Resolve in the stated zone. `date -j` has no tz-interpret flag, so TZ= it.
      C="$(TZ="$MSG_TZ" date -j -f '%Y-%m-%d %H:%M' "$(TZ="$MSG_TZ" date +%F) $WALL" +%s 2>/dev/null)"
      [ -n "$C" ] && PRECISION="exact ($MSG_TZ)"
    else
      C="$(date -j -f '%Y-%m-%d %H:%M' "$(date +%F) $WALL" +%s 2>/dev/null)"
      [ -n "$C" ] && PRECISION="exact (assumed local)"
    fi
    # A reset time already past means it's tomorrow's.
    [ -n "$C" ] && { [ "$C" -le "$NOW" ] && C=$((C + 86400)); RESET_EPOCH="$C"; }
  fi
fi

# Fallback: the usual rolling window.
if [ -z "$RESET_EPOCH" ]; then
  WINDOW="${CLAUDE_LIMIT_WINDOW_HOURS:-5}"
  RESET_EPOCH=$((NOW + WINDOW*3600))
  PRECISION="estimated (+${WINDOW}h — no reset time in the error text)"
fi

RESET_HHMM="$(date -r "$RESET_EPOCH" '+%H:%M' 2>/dev/null)"
RESET_FULL="$(date -r "$RESET_EPOCH" '+%a %H:%M %Z' 2>/dev/null)"
RESET_ISO="$(date -u -r "$RESET_EPOCH" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)"

# --- Don't send twice for the same window ----------------------------------
# Several turns can fail in a row; one SMS per limit window is the useful number.
if [ -f "$STATE" ]; then
  LAST="$(cat "$STATE" 2>/dev/null || echo 0)"
  case "$LAST" in ''|*[!0-9]*) LAST=0 ;; esac
  if [ "$NOW" -lt "$LAST" ]; then
    log "suppressed duplicate (window until $(date -r "$LAST" '+%F %T'))"
    exit 0
  fi
fi
printf '%s' "$RESET_EPOCH" > "$STATE" 2>/dev/null

PROJECT="$(basename "${CWD:-unknown}")"
log "limit hit | project=$PROJECT | reset=$RESET_FULL ($PRECISION) | session=$SID"


# Quiet-hours config lives in the credentials file.
[ -r "$CONF" ] && . "$CONF" 2>/dev/null
# --- Quiet hours -----------------------------------------------------------
# Nobody gets up at 2am to code. But dropping the message loses the information,
# so anything that would land in the quiet window is DEFERRED to the morning
# rather than discarded — you wake up knowing what happened, not to silence.
QH_START="${QUIET_HOURS_START:-22}"
QH_END="${QUIET_HOURS_END:-7}"

is_quiet() {  # is_quiet <epoch>
  local h; h="$(date -r "$1" '+%H' 2>/dev/null)"; h="${h#0}"; [ -n "$h" ] || return 1
  if [ "$QH_START" -gt "$QH_END" ]; then      # window crosses midnight (22 -> 7)
    [ "$h" -ge "$QH_START" ] || [ "$h" -lt "$QH_END" ]
  else
    [ "$h" -ge "$QH_START" ] && [ "$h" -lt "$QH_END" ]
  fi
}

next_wake() {  # next_wake <epoch> -> first non-quiet moment at or after it
  local e="$1" d
  d="$(date -r "$e" '+%Y-%m-%d' 2>/dev/null)"
  local today_end tomorrow_end
  today_end="$(date -j -f '%Y-%m-%d %H:%M' "$d $(printf '%02d:00' "$QH_END")" +%s 2>/dev/null)"
  if [ "$e" -lt "$today_end" ]; then printf '%s' "$today_end"; return; fi
  tomorrow_end=$((today_end + 86400))
  printf '%s' "$tomorrow_end"
}

QUIET_NOW=0; QUIET_RESET=0
is_quiet "$NOW"         && QUIET_NOW=1
is_quiet "$RESET_EPOCH" && QUIET_RESET=1


# --- Send ------------------------------------------------------------------
if [ "$DRY" = 1 ]; then
  echo "now:          $(date -r "$NOW" '+%a %H:%M %Z')$([ "$QUIET_NOW" = 1 ] && echo '  [quiet hours]')"
  echo "reset parsed: $RESET_FULL  ($PRECISION)$([ "$QUIET_RESET" = 1 ] && echo '  [quiet hours]')"
  if [ "$QUIET_NOW" = 1 ] && [ "$QUIET_RESET" = 1 ]; then
    echo "routing:      ONE combined sms at $(date -r "$(next_wake "$RESET_EPOCH")" '+%a %H:%M')"
  elif [ "$QUIET_NOW" = 1 ]; then
    echo "routing:      immediate SUPPRESSED; reset sms at $RESET_HHMM"
  elif [ "$QUIET_RESET" = 1 ]; then
    echo "routing:      immediate now; reset sms DEFERRED to $(date -r "$(next_wake "$RESET_EPOCH")" '+%a %H:%M')"
  else
    echo "routing:      immediate now; reset sms at $RESET_HHMM"
  fi
  if [ -r "$CONF" ]; then
    # shellcheck disable=SC1090
    . "$CONF" 2>/dev/null
    echo "creds:        ${TWILIO_ACCOUNT_SID:+account ok} ${TWILIO_TO:+to ok} ${TWILIO_MESSAGING_SERVICE_SID:+messaging-service ok}"
    [ -z "${TWILIO_MESSAGING_SERVICE_SID:-}" ] && echo "              NOTE: no messaging service — the reset SMS cannot be scheduled"
  else echo "creds:        none at $CONF"; fi
  echo "(dry run — nothing sent)"
  exit 0
fi
# Texting "pause 24h" to the Twilio number suppresses alerts. Checked here,
# against live message history, so there is no server to run and nothing to keep
# alive while you're away. The reset time is still logged either way.
if "$HOME/.claude/bin/sms-control.sh" check >/dev/null 2>&1; then :; else
  PAUSED_UNTIL="$(cat "$HOME/.claude/.sms-pause-cache" 2>/dev/null)"
  log "alerts paused${PAUSED_UNTIL:+ until $PAUSED_UNTIL} — nothing sent (reset was $RESET_FULL)"
  exit 0
fi

if [ ! -r "$CONF" ]; then
  log "no $CONF — logged only. Copy .twilio.env.example and fill it in to get SMS."
  exit 0
fi
# shellcheck disable=SC1090
. "$CONF" 2>/dev/null

: "${TWILIO_ACCOUNT_SID:=}"; : "${TWILIO_AUTH_TOKEN:=}"
: "${TWILIO_FROM:=}"; : "${TWILIO_TO:=}"; : "${TWILIO_MESSAGING_SERVICE_SID:=}"
if [ -z "$TWILIO_ACCOUNT_SID" ] || [ -z "$TWILIO_AUTH_TOKEN" ] || [ -z "$TWILIO_TO" ]; then
  log "incomplete credentials in $CONF — logged only"
  exit 0
fi

# Overridable so the send path can be exercised against a local mock without
# touching Twilio. Defaults to the real API.
API_BASE="${TWILIO_API_BASE:-https://api.twilio.com}"
API="$API_BASE/2010-04-01/Accounts/$TWILIO_ACCOUNT_SID/Messages.json"

send() { # send <body> [send_at_iso]
  local body="$1" at="${2:-}"
  local -a args=(-sS -o /dev/null -w '%{http_code}' -X POST "$API"
                 -u "$TWILIO_ACCOUNT_SID:$TWILIO_AUTH_TOKEN"
                 --data-urlencode "To=$TWILIO_TO"
                 --data-urlencode "Body=$body")
  if [ -n "$at" ]; then
    # Scheduled sends REQUIRE a Messaging Service SID; a From number is rejected.
    args+=(--data-urlencode "MessagingServiceSid=$TWILIO_MESSAGING_SERVICE_SID"
           --data-urlencode "ScheduleType=fixed" --data-urlencode "SendAt=$at")
  elif [ -n "$TWILIO_MESSAGING_SERVICE_SID" ]; then
    args+=(--data-urlencode "MessagingServiceSid=$TWILIO_MESSAGING_SERVICE_SID")
  else
    args+=(--data-urlencode "From=$TWILIO_FROM")
  fi
  curl --max-time 15 "${args[@]}" 2>/dev/null
}

sched_iso() { date -u -r "$1" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null; }
HAVE_SVC=1; [ -n "$TWILIO_MESSAGING_SERVICE_SID" ] || HAVE_SVC=0

if [ "$QUIET_NOW" = 1 ] && [ "$QUIET_RESET" = 1 ]; then
  # Both ends fall inside quiet hours: one combined message in the morning
  # beats two, and beats waking you for either.
  WAKE="$(next_wake "$RESET_EPOCH")"
  if [ "$HAVE_SVC" = 0 ]; then
    log "quiet hours ($QH_START-$QH_END) and no messaging service — nothing sent, see this log"
  else
    CODE="$(send "Claude limit hit ($PROJECT) $(date '+%H:%M') and reset at ${RESET_HHMM}. You're good to go. Resume: claude --resume ${SID:0:8}" "$(sched_iso "$WAKE")")"
    log "quiet hours — single combined sms deferred to $(date -r "$WAKE" '+%a %H:%M') -> HTTP $CODE"
  fi

elif [ "$QUIET_NOW" = 1 ]; then
  # Asleep now, awake by reset: skip the "limit hit" text, keep the reset one.
  log "quiet hours — suppressed the immediate sms (reset at $RESET_HHMM is outside quiet hours)"
  DELTA=$((RESET_EPOCH - NOW))
  if [ "$HAVE_SVC" = 0 ]; then log "no messaging service — reset sms skipped"
  elif [ "$DELTA" -lt 900 ]; then log "reset in ${DELTA}s — under Twilio's 15min minimum, skipped"
  else
    CODE2="$(send "Claude limit reset ($PROJECT). Pick up where you left off: claude --resume ${SID:0:8}" "$RESET_ISO")"
    log "scheduled reset sms for $RESET_ISO -> HTTP $CODE2"
  fi

else
  # Awake now — send the alert immediately.
  CODE="$(send "Claude limit hit ($PROJECT) $(date '+%H:%M'). Resets ${RESET_FULL}. Resume: claude --resume ${SID:0:8}")"
  log "immediate sms -> HTTP $CODE"

  TARGET="$RESET_EPOCH"; NOTE=""
  if [ "$QUIET_RESET" = 1 ]; then
    TARGET="$(next_wake "$RESET_EPOCH")"
    NOTE=" (reset at $RESET_HHMM is in quiet hours — deferred)"
  fi
  DELTA=$((TARGET - NOW))
  if [ "$HAVE_SVC" = 0 ]; then
    log "no TWILIO_MESSAGING_SERVICE_SID — skipping the reset SMS (scheduling needs one)"
  elif [ "$DELTA" -lt 900 ]; then
    log "reset sms would be in ${DELTA}s — under Twilio's 15min minimum, skipped"
  else
    BODY="Claude limit reset ($PROJECT). Pick up where you left off: claude --resume ${SID:0:8}"
    [ -n "$NOTE" ] && BODY="Claude limit reset at ${RESET_HHMM} ($PROJECT). Resume: claude --resume ${SID:0:8}"
    CODE2="$(send "$BODY" "$(sched_iso "$TARGET")")"
    log "scheduled reset sms for $(date -r "$TARGET" '+%a %H:%M')${NOTE} -> HTTP $CODE2"
  fi
fi

exit 0
