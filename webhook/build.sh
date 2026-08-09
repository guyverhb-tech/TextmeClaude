#!/usr/bin/env bash
# Generate api/sms.js from the template, baking in a fresh capability token and
# the SHA-256 pins of your two numbers.
#
#   ./build.sh                       # reads numbers from ~/.claude/.twilio.env
#   ./build.sh +15551234567 +15559876543   # <your-mobile> <twilio-number>
#
# The output and .build-constants are gitignored — they contain the live token.
set -u
cd "$(dirname "$0")" || exit 2
FROM="${1:-}"; TO="${2:-}"
if [ -z "$FROM" ] || [ -z "$TO" ]; then
  CONF="$HOME/.claude/.twilio.env"
  [ -r "$CONF" ] || { echo "usage: ./build.sh <your-mobile> <twilio-number>" >&2; exit 2; }
  # shellcheck disable=SC1090
  . "$CONF"
  FROM="${TWILIO_TO:-}"; TO="${TWILIO_FROM:-}"
fi
[ -n "$FROM" ] && [ -n "$TO" ] || { echo "need both numbers in E.164" >&2; exit 2; }

sha() { printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; }
TOKEN="$(head -c 24 /dev/urandom | xxd -p -c 256)"
FROM_HASH="$(sha "$FROM")"; TO_HASH="$(sha "$TO")"

printf 'TOKEN=%s\nFROM_HASH=%s\nTO_HASH=%s\n' "$TOKEN" "$FROM_HASH" "$TO_HASH" > .build-constants
chmod 600 .build-constants
sed -e "s|__TOKEN__|$TOKEN|g" -e "s|__FROM_HASH__|$FROM_HASH|g" -e "s|__TO_HASH__|$TO_HASH|g" \
    api/sms.template.js > api/sms.js

echo "built api/sms.js"
echo
echo "  Webhook URL for Twilio (Phone Numbers -> your number -> A message comes in):"
echo "    https://<your-deployment>.vercel.app/api/sms?k=$TOKEN"
echo
echo "  That token is the only thing stopping the internet POSTing here."
echo "  It belongs in Twilio's config and nowhere else — not git, not a screenshot."
