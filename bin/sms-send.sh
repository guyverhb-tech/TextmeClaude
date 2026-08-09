#!/usr/bin/env bash
# Send one SMS to the owner. The counterpart of limit-notify.sh's send path,
# as a standalone tool so unattended jobs and the SMS drain can reply.
#
#   sms-send.sh "message body"
#
# To is pinned to TWILIO_TO from ~/.claude/.twilio.env — there is deliberately
# no flag to change the destination. If you need to text someone else, that's
# not this tool.

set -u
CONF="$HOME/.claude/.twilio.env"
LOG="$HOME/.claude/autonomous/logs/sms-send.log"
mkdir -p "$(dirname "$LOG")" 2>/dev/null

BODY="${1:-}"
[ -n "$BODY" ] || { echo "usage: sms-send.sh \"message\"" >&2; exit 2; }
# SMS segments are 160 chars; 3 segments is plenty for a status. Truncate hard
# rather than surprise-billing a novel.
BODY="$(printf '%s' "$BODY" | head -c 460)"

[ -r "$CONF" ] || { echo "no $CONF — run setup-twilio.sh first" >&2; exit 1; }
# shellcheck disable=SC1090
. "$CONF" 2>/dev/null
: "${TWILIO_ACCOUNT_SID:=}"; : "${TWILIO_AUTH_TOKEN:=}"
: "${TWILIO_FROM:=}"; : "${TWILIO_TO:=}"; : "${TWILIO_MESSAGING_SERVICE_SID:=}"
if [ -z "$TWILIO_ACCOUNT_SID" ] || [ -z "$TWILIO_AUTH_TOKEN" ] || [ -z "$TWILIO_TO" ]; then
  echo "incomplete credentials in $CONF" >&2; exit 1
fi

API="${TWILIO_API_BASE:-https://api.twilio.com}/2010-04-01/Accounts/$TWILIO_ACCOUNT_SID/Messages.json"
args=(-sS -o /dev/null -w '%{http_code}' -X POST "$API"
      -u "$TWILIO_ACCOUNT_SID:$TWILIO_AUTH_TOKEN"
      --data-urlencode "To=$TWILIO_TO"
      --data-urlencode "Body=$BODY")
if [ -n "$TWILIO_MESSAGING_SERVICE_SID" ]; then
  args+=(--data-urlencode "MessagingServiceSid=$TWILIO_MESSAGING_SERVICE_SID")
else
  args+=(--data-urlencode "From=$TWILIO_FROM")
fi

CODE="$(curl --max-time 15 "${args[@]}" 2>/dev/null)"
printf '%s | HTTP %s | %.60s\n' "$(date '+%F %T')" "$CODE" "$BODY" >> "$LOG"
case "$CODE" in 2*) exit 0 ;; *) exit 1 ;; esac
