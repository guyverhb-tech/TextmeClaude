#!/usr/bin/env bash
# Install TextmeClaude into ~/.claude/.
#
#   ./install.sh                 # everything: alerts + inbound verbs
#   ./install.sh --alerts-only   # outbound alerts only, no poller, no webhook
#   ./install.sh --uninstall
#
# Idempotent. Never overwrites ~/.claude/.twilio.env, and never touches an
# existing hook entry it didn't create.

set -u
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/.claude"
LABEL="com.textmeclaude.drain"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
MODE="full"

while [ $# -gt 0 ]; do
  case "$1" in
    --alerts-only) MODE="alerts"; shift ;;
    --uninstall)   MODE="uninstall"; shift ;;
    *) shift ;;
  esac
done

say() { printf '  %-46s %s\n' "$1" "$2"; }

if [ "$MODE" = "uninstall" ]; then
  launchctl unload "$PLIST" 2>/dev/null && say "launchd poller" "unloaded"
  rm -f "$PLIST"
  python3 - "$DEST/settings.json" <<'PY' 2>/dev/null
import json,sys,os
p=sys.argv[1]
if not os.path.exists(p): raise SystemExit
d=json.load(open(p)); h=d.get("hooks",{})
for ev in list(h):
    h[ev]=[e for e in h[ev] if not any("limit-notify" in x.get("command","") for x in e.get("hooks",[]))]
    if not h[ev]: del h[ev]
json.dump(d, open(p,"w"), indent=2); print("  removed the hook from settings.json")
PY
  for f in sms-drain.sh sms-send.sh sms-control.sh setup-twilio.sh queue.sh; do rm -f "$DEST/bin/$f"; done
  rm -f "$DEST/hooks/limit-notify.sh"
  say "scripts" "removed"
  echo
  echo "  Left alone on purpose: ~/.claude/.twilio.env (your credentials),"
  echo "  ~/.claude/autonomous/ (logs and inbox), and bin/unattended.sh"
  echo "  (shared with other tooling). Delete them yourself if you want them gone."
  exit 0
fi

command -v python3 >/dev/null 2>&1 || { echo "python3 is required" >&2; exit 1; }
command -v curl    >/dev/null 2>&1 || { echo "curl is required" >&2; exit 1; }

mkdir -p "$DEST/bin" "$DEST/hooks/lib" "$DEST/autonomous/logs"

# --- scripts ---------------------------------------------------------------
install -m 755 "$SRC/hooks/limit-notify.sh" "$DEST/hooks/limit-notify.sh"
install -m 644 "$SRC/hooks/lib/json.sh"     "$DEST/hooks/lib/json.sh"
say "hooks/limit-notify.sh" "installed"

FILES="sms-send.sh sms-control.sh setup-twilio.sh"
# queue.sh backs the Q verb; without it Q silently files nothing.
[ "$MODE" = "full" ] && FILES="$FILES sms-drain.sh queue.sh"
for f in $FILES; do install -m 755 "$SRC/bin/$f" "$DEST/bin/$f"; done
say "bin/ ($(echo $FILES | wc -w | tr -d ' ') scripts)" "installed"

# unattended.sh powers the R verb. Don't clobber a newer local copy.
if [ "$MODE" = "full" ]; then
  if [ -f "$DEST/bin/unattended.sh" ]; then
    say "bin/unattended.sh" "already present, left alone"
  else
    install -m 755 "$SRC/bin/unattended.sh" "$DEST/bin/unattended.sh"
    say "bin/unattended.sh" "installed (powers the R verb)"
  fi
fi

# --- config ----------------------------------------------------------------
if [ -f "$DEST/.twilio.env" ]; then
  say ".twilio.env" "already exists, NOT overwritten"
else
  install -m 600 "$SRC/.twilio.env.example" "$DEST/.twilio.env"
  say ".twilio.env" "created from example — fill it in"
fi
install -m 644 "$SRC/.twilio.env.example" "$DEST/.twilio.env.example"

# --- settings.json ---------------------------------------------------------
python3 - "$DEST/settings.json" <<'PY'
import json,sys,os,collections
p=sys.argv[1]
d=collections.OrderedDict()
if os.path.exists(p):
    try: d=json.load(open(p), object_pairs_hook=collections.OrderedDict)
    except Exception:
        print("  settings.json is not valid JSON — fix it, then re-run"); raise SystemExit(1)
h=d.setdefault("hooks", collections.OrderedDict())
arr=h.setdefault("StopFailure", [])
cmd="$HOME/.claude/hooks/limit-notify.sh"
if any(cmd in x.get("command","") for e in arr for x in e.get("hooks",[])):
    print("  %-46s %s" % ("settings.json StopFailure hook","already wired"))
else:
    # No matcher: a session limit may not be classified as `rate_limit`, and the
    # script filters on error type AND message text. Matching narrowly here would
    # silently disable the whole thing.
    arr.append({"hooks":[{"type":"command","command":cmd,"timeout":30}]})
    json.dump(d, open(p,"w"), indent=2)
    print("  %-46s %s" % ("settings.json StopFailure hook","added"))
PY

# --- launchd poller --------------------------------------------------------
if [ "$MODE" = "full" ]; then
  mkdir -p "$HOME/Library/LaunchAgents"
  PATH_LINE="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  sed -e "s|__LABEL__|$LABEL|g" -e "s|__HOME__|$HOME|g" -e "s|__PATH__|$PATH_LINE|g" \
      "$SRC/launchd/drain.plist.template" > "$PLIST"
  plutil -lint "$PLIST" >/dev/null 2>&1 || { echo "  generated plist is invalid" >&2; exit 1; }
  launchctl unload "$PLIST" 2>/dev/null
  launchctl load "$PLIST" 2>/dev/null && say "launchd poller (60s)" "loaded"
fi

echo
echo "  Next:"
echo "    1. Twilio side — docs/TWILIO-SETUP.md (account, number, Messaging Service)"
echo "    2. Fill in   ~/.claude/.twilio.env"
echo "    3. Check it  ~/.claude/bin/setup-twilio.sh --check"
echo "    4. Test it   ~/.claude/hooks/limit-notify.sh --dry-run \\"
echo "                   --text \"You've hit your session limit · resets 11:40am (Europe/London)\""
[ "$MODE" = "full" ] && echo "    5. Deploy    webhook/  (see docs/TWILIO-SETUP.md step 4)"
