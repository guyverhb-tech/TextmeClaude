#!/usr/bin/env bash
# Fill in ~/.claude/.twilio.env without secrets passing through a chat window.
#
#   setup-twilio.sh --from-env ~/path/to/an/existing/.env --to +15551234567
#   setup-twilio.sh --to +15551234567           # set the destination only
#   setup-twilio.sh --list-services             # find/create the Messaging Service SID
#   setup-twilio.sh --check                     # what's set, what's missing
#   setup-twilio.sh --whoami                    # WHICH Twilio account is this?
#
# --from-env copies TWILIO_ACCOUNT_SID / AUTH_TOKEN / a from-number out of a .env
# you already own. Values are read and written directly; none are ever printed.

set -u
CONF="$HOME/.claude/.twilio.env"
EXAMPLE="$HOME/.claude/.twilio.env.example"
SRC=""; TO=""; SVC=""; ACTION="setup"

while [ $# -gt 0 ]; do
  case "$1" in
    --from-env)      SRC="$2"; shift 2 ;;
    --to)            TO="$2"; shift 2 ;;
    --list-services) ACTION="services"; shift ;;
    --whoami)        ACTION="whoami"; shift ;;
    --service)       SVC="$2"; shift 2 ;;
    --check)         ACTION="check"; shift ;;
    *) shift ;;
  esac
done

# Read one KEY=value from a file without echoing it.
getval() { sed -n "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" "$1" 2>/dev/null \
           | head -1 | sed 's/^["'\'']//; s/["'\'']$//' | tr -d '\r'; }
setval() { # setval KEY VALUE — replace in place or append
  local k="$1" v="$2"
  if grep -qE "^[[:space:]]*$k=" "$CONF" 2>/dev/null; then
    python3 - "$CONF" "$k" "$v" <<'PY'
import sys,re
p,k,v=sys.argv[1:4]
out=[]
for line in open(p):
    out.append(re.sub(rf'^(\s*{re.escape(k)}=).*$', lambda m: m.group(1)+v, line.rstrip('\n'))+'\n')
open(p,'w').writelines(out)
PY
  else printf '%s=%s\n' "$k" "$v" >> "$CONF"; fi
}
mask() { local v="$1"; [ -n "$v" ] && printf '%s… (%s chars)' "${v:0:4}" "${#v}" || printf 'unset'; }

# --- ensure the file exists, locked down ----------------------------------
if [ ! -f "$CONF" ]; then
  [ -f "$EXAMPLE" ] && cp "$EXAMPLE" "$CONF" || : > "$CONF"
  chmod 600 "$CONF"
  echo "created $CONF (chmod 600)"
fi
chmod 600 "$CONF"

# --- check ----------------------------------------------------------------
if [ "$ACTION" = "check" ]; then
  # shellcheck disable=SC1090
  . "$CONF" 2>/dev/null
  echo "in $CONF:"
  printf '  %-30s %s\n' "TWILIO_ACCOUNT_SID"           "$(mask "${TWILIO_ACCOUNT_SID:-}")"
  printf '  %-30s %s\n' "TWILIO_AUTH_TOKEN"            "$(mask "${TWILIO_AUTH_TOKEN:-}")"
  printf '  %-30s %s\n' "TWILIO_FROM"                  "${TWILIO_FROM:-unset}"
  printf '  %-30s %s\n' "TWILIO_TO"                    "${TWILIO_TO:-unset}"
  printf '  %-30s %s\n' "TWILIO_MESSAGING_SERVICE_SID" "${TWILIO_MESSAGING_SERVICE_SID:-unset — reset SMS cannot be scheduled}"
  exit 0
fi


# --- whoami: which account do these credentials belong to? ----------------
identify() { # identify <sid> <token>
  curl -sS --max-time 20 -u "$1:$2" "https://api.twilio.com/2010-04-01/Accounts/$1.json" 2>/dev/null \
  | python3 -c "
import json,sys
try: d=json.load(sys.stdin)
except Exception: print('  could not reach Twilio'); raise SystemExit
if d.get('status') is None and d.get('message'):
    print('  AUTH FAILED:', d.get('message')); raise SystemExit
sub = d.get('owner_account_sid') != d.get('sid')
print(f\"  account:  {d.get('friendly_name')}\")
print(f\"  sid:      {d.get('sid')}\")
print(f\"  type:     {d.get('type')}   status: {d.get('status')}\")
print(f\"  created:  {d.get('date_created')}\")
print('  ' + ('SUBACCOUNT — owned by ' + str(d.get('owner_account_sid')) + '. If that parent is an employer org, this is NOT personal.'
              if sub else 'standalone parent account (not a subaccount of an organisation)'))
"
  curl -sS --max-time 20 -u "$1:$2" \
    "https://api.twilio.com/2010-04-01/Accounts/$1/IncomingPhoneNumbers.json?PageSize=10" 2>/dev/null \
  | python3 -c "
import json,sys
try: n=json.load(sys.stdin).get('incoming_phone_numbers',[])
except Exception: raise SystemExit
print(f'  numbers:  {len(n)}')
for x in n[:6]: print(f\"     {x.get('phone_number')}\")
"
}

if [ "$ACTION" = "whoami" ]; then
  if [ -n "$SRC" ]; then
    SRC="${SRC/#\~/$HOME}"
    identify "$(getval "$SRC" TWILIO_ACCOUNT_SID)" "$(getval "$SRC" TWILIO_AUTH_TOKEN)"
  else
    # shellcheck disable=SC1090
    . "$CONF" 2>/dev/null
    [ -n "${TWILIO_ACCOUNT_SID:-}" ] || { echo "no credentials in $CONF yet"; exit 2; }
    identify "$TWILIO_ACCOUNT_SID" "$TWILIO_AUTH_TOKEN"
  fi
  echo
  echo "  Confirm it is yours: log in at twilio.com and check the account email"
  echo "  matches your personal one, and that the number above is one you recognise."
  exit 0
fi

# --- list / create the Messaging Service ----------------------------------
if [ "$ACTION" = "services" ]; then
  # shellcheck disable=SC1090
  . "$CONF" 2>/dev/null
  if [ -z "${TWILIO_ACCOUNT_SID:-}" ] || [ -z "${TWILIO_AUTH_TOKEN:-}" ]; then
    echo "set TWILIO_ACCOUNT_SID and TWILIO_AUTH_TOKEN first (--from-env ...)"; exit 2
  fi
  echo "Messaging Services on ${TWILIO_ACCOUNT_SID:0:6}…:"
  curl -sS --max-time 20 -u "$TWILIO_ACCOUNT_SID:$TWILIO_AUTH_TOKEN" \
    "https://messaging.twilio.com/v1/Services?PageSize=20" \
  | python3 -c "
import json,sys
try: d=json.load(sys.stdin)
except Exception: print('  could not parse response'); raise SystemExit
if 'message' in d and 'services' not in d:
    print('  API error:', d.get('message')); raise SystemExit
s=d.get('services',[])
if not s:
    print('  none yet. Create one:')
    print('    twilio api:messaging:v1:services:create --friendly-name claude-alerts')
    print('  then add your number to its sender pool in the console, and re-run --list-services')
for x in s: print(f\"  {x['sid']}  {x.get('friendlyName','')}\")
"
  echo
  echo "then: $0 --service MGxxxxxxxx   (or paste it into $CONF)"
  exit 0
fi

# --- setup ----------------------------------------------------------------
if [ -n "$SRC" ]; then
  SRC="${SRC/#\~/$HOME}"
  [ -r "$SRC" ] || { echo "cannot read $SRC" >&2; exit 2; }
  SID="$(getval "$SRC" TWILIO_ACCOUNT_SID)"
  TOK="$(getval "$SRC" TWILIO_AUTH_TOKEN)"
  FROM="$(getval "$SRC" TWILIO_FROM_NUMBER)"; [ -n "$FROM" ] || FROM="$(getval "$SRC" TWILIO_PHONE_NUMBER)"
  [ -n "$FROM" ] || FROM="$(getval "$SRC" TWILIO_FROM)"
  [ -n "$SID" ] && { setval TWILIO_ACCOUNT_SID "$SID"; echo "  TWILIO_ACCOUNT_SID  <- $(mask "$SID")"; }
  [ -n "$TOK" ] && { setval TWILIO_AUTH_TOKEN  "$TOK"; echo "  TWILIO_AUTH_TOKEN   <- $(mask "$TOK")"; }
  [ -n "$FROM" ] && { setval TWILIO_FROM       "$FROM"; echo "  TWILIO_FROM         <- $FROM"; }
fi
[ -n "$TO" ]  && { setval TWILIO_TO "$TO"; echo "  TWILIO_TO           <- $TO"; }
[ -n "$SVC" ] && { setval TWILIO_MESSAGING_SERVICE_SID "$SVC"; echo "  TWILIO_MESSAGING_SERVICE_SID <- $SVC"; }

echo
if [ -n "$SRC" ]; then
  echo "the account these credentials belong to:"
  # shellcheck disable=SC1090
  . "$CONF" 2>/dev/null
  identify "${TWILIO_ACCOUNT_SID:-}" "${TWILIO_AUTH_TOKEN:-}"
  echo
fi
"$0" --check
echo
echo "next:"
echo "  1. $0 --list-services        # get the MG… SID (needed for the reset SMS)"
echo "  2. ~/.claude/hooks/limit-notify.sh --dry-run \\"
echo "       --text \"You've hit your session limit · resets 11:40am (Europe/London)\""
