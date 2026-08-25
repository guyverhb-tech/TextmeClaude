#!/usr/bin/env bash
# Pull replies you texted to the Twilio number and hand them to Claude.
#
# Twilio's message log is the queue — the webhook (sms-bridge on Vercel) only
# validates and acks. This polls the log, so a reply sent while the laptop was
# shut is processed on wake, in order, exactly once.
#
#   launchd runs this every 60s (com.textmeclaude.drain)
#   sms-drain.sh --once     # manual run
#   sms-drain.sh --status   # cursor + last log lines
#
# Verbs (first word of the text, case-insensitive):
#   R / RESUME  — bounded read-only status run via unattended.sh, reply by SMS
#   PAUSE [dur] — mute limit alerts (default 24h; 3h/2d/1w/"a week" understood)
#                 and cancel any reset SMS already queued at Twilio
#   UNPAUSE     — un-mute. Deliberately NOT "resume", which already means status.
#   KILL/ABORT  — stop any running unattended job. The only brake reachable from
#                 outside the machine; safe by construction, so no confirmation.
#   Q <repo>: <task> — capture an idea as a queue DRAFT (needs fleshing out at a
#                 desk before the overnight runner will touch it)
#   WHEN        — when does the session limit reset?
#   HELP        — the verb list
#   anything    — appended to ~/.claude/autonomous/sms-inbox.md + notification,
#                 then offered to executables in SMS_HANDLER_DIR (default
#                 ~/.claude/sms-handlers), lexical order, first exit 0 wins
#
# Only messages From=TWILIO_TO (you) To=TWILIO_FROM (the bridge number) are
# ever considered — same allowlist as the webhook, enforced independently here.

set -u
CONF="$HOME/.claude/.twilio.env"
BASE="$HOME/.claude/autonomous"
INBOX="$BASE/sms-inbox.md"
SEEN="$BASE/.sms-seen"          # processed message SIDs, most recent last
LOCK="$BASE/.sms-drain.lock"
LOG="$BASE/logs/sms-drain.log"
mkdir -p "$BASE/logs" 2>/dev/null

log() { printf '%s | %s\n' "$(date '+%F %T')" "$1" >> "$LOG"; }

case "${1:-}" in
  --status)
    echo "seen: $(wc -l < "$SEEN" 2>/dev/null || echo 0) messages"
    tail -5 "$LOG" 2>/dev/null
    exit 0 ;;
esac

[ -r "$CONF" ] || exit 0
# shellcheck disable=SC1090
. "$CONF" 2>/dev/null
: "${TWILIO_ACCOUNT_SID:=}"; : "${TWILIO_AUTH_TOKEN:=}"
: "${TWILIO_FROM:=}"; : "${TWILIO_TO:=}"
{ [ -n "$TWILIO_ACCOUNT_SID" ] && [ -n "$TWILIO_AUTH_TOKEN" ] && [ -n "$TWILIO_FROM" ] && [ -n "$TWILIO_TO" ]; } || exit 0

# One drain at a time; a stale lock (>15 min) is from a crash, not a run.
if [ -d "$LOCK" ]; then
  AGE=$(( $(date +%s) - $(stat -f %m "$LOCK" 2>/dev/null || stat -c %Y "$LOCK" 2>/dev/null || date +%s) ))
  [ "$AGE" -lt 900 ] && exit 0
  rmdir "$LOCK" 2>/dev/null
fi
mkdir "$LOCK" 2>/dev/null || exit 0
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

API="${TWILIO_API_BASE:-https://api.twilio.com}/2010-04-01/Accounts/$TWILIO_ACCOUNT_SID"
RAW="$(curl -sS --max-time 20 -u "$TWILIO_ACCOUNT_SID:$TWILIO_AUTH_TOKEN" \
      "$API/Messages.json?To=$(printf '%s' "$TWILIO_FROM" | sed 's/+/%2B/')&From=$(printf '%s' "$TWILIO_TO" | sed 's/+/%2B/')&PageSize=20" 2>/dev/null)"
[ -n "$RAW" ] || exit 0

# Emit "SID<TAB>BODY" oldest-first for inbound messages only.
NEW="$(printf '%s' "$RAW" | python3 -c '
import json,sys
try: d=json.load(sys.stdin)
except Exception: raise SystemExit
msgs=[m for m in d.get("messages",[]) if m.get("direction")=="inbound"]
for m in reversed(msgs):
    body=(m.get("body") or "").replace("\t"," ").replace("\n"," ").strip()
    # No nested single quotes: this whole block lives inside a shell '...' string,
    # and m.get('"'"'sid'"'"') would terminate it — which it silently did, so the
    # drain never processed a message.
    sys.stdout.write(str(m.get("sid")) + "\t" + body + "\n")
' 2>/dev/null)"
[ -n "$NEW" ] || exit 0

# First run: mark history as seen without acting, so old texts don't replay.
if [ ! -f "$SEEN" ]; then
  printf '%s\n' "$NEW" | cut -f1 > "$SEEN"
  log "bootstrap: marked $(wc -l < "$SEEN" | tr -d ' ') existing messages as seen"
  exit 0
fi

printf '%s\n' "$NEW" | while IFS="$(printf '\t')" read -r SID BODY; do
  [ -n "$SID" ] || continue
  grep -qxF "$SID" "$SEEN" 2>/dev/null && continue
  printf '%s\n' "$SID" >> "$SEEN"

  log "inbound $SID: ${BODY:0:80}"
  { printf -- '---\n### %s\n%s\n' "$(date '+%F %T')" "$BODY"; } >> "$INBOX"
  osascript -e "display notification \"${BODY:0:120}\" with title \"SMS to Claude\"" 2>/dev/null

  VERB="$(printf '%s' "$BODY" | awk '{print toupper($1)}')"


  if [ "$VERB" = "KILL" ] || [ "$VERB" = "ABORT" ] || [ "$VERB" = "STOP" ]; then
    RUNDIR="$HOME/.claude/autonomous/running"
    KILLED=""; N=0
    for pf in "$RUNDIR"/*.pid; do
      [ -f "$pf" ] || continue
      P="$(head -1 "$pf" 2>/dev/null)"; J="$(sed -n 2p "$pf" 2>/dev/null)"
      case "$P" in ''|*[!0-9]*) continue ;; esac
      if kill -TERM "-$P" 2>/dev/null || kill -TERM "$P" 2>/dev/null; then
        KILLED="$KILLED ${J:-$P}"; N=$((N+1)); rm -f "$pf"
      fi
    done
    log "KILL — stopped ${N} job(s):${KILLED:- none}"
    if [ "$N" -gt 0 ]; then
      "$HOME/.claude/bin/sms-send.sh" "Claude: stopped$KILLED. Any partial work is on its branch, uncommitted changes left alone." 2>/dev/null
    else
      "$HOME/.claude/bin/sms-send.sh" "Claude: nothing running to stop." 2>/dev/null
    fi
    continue
  fi

  if [ "$VERB" = "Q" ] || [ "$VERB" = "QUEUE" ]; then
    REST="$(printf '%s' "$BODY" | cut -d' ' -f2-)"
    HINT=""; TASKTXT="$REST"
    case "$REST" in *:*) HINT="$(printf '%s' "$REST" | cut -d: -f1 | tr -d ' ')"
                         TASKTXT="$(printf '%s' "$REST" | cut -d: -f2- | sed 's/^ *//')" ;; esac
    REPO=""; FOUND=""
    if [ -n "$HINT" ]; then
      # Where to look for repos. Override REPO_ROOTS in ~/.claude/.twilio.env
      # (space-separated) if your projects live elsewhere.
      : "${REPO_ROOTS:=$HOME/Documents $HOME/Desktop $HOME/src $HOME/code $HOME/projects}"
      # shellcheck disable=SC2086
      FOUND="$(find $REPO_ROOTS -maxdepth 2 -type d -iname "*${HINT}*" \
               -not -path "*/node_modules/*" 2>/dev/null | head -1)"
      REPO="$FOUND"
      [ -n "$REPO" ] && [ -d "$REPO/.git" ] || REPO=""
    fi
    # Distinguish "no directory matched" from "matched but isn't a git repo" —
    # they need different fixes, and a vague reply from a phone is useless.
    if [ -z "$TASKTXT" ]; then
      "$HOME/.claude/bin/sms-send.sh" "Claude: format is  Q <repo>: <task>   e.g. Q cairn: add cursor pagination" 2>/dev/null
      continue
    fi
    if [ -z "$REPO" ]; then
      if [ -n "$FOUND" ]; then
        "$HOME/.claude/bin/sms-send.sh" "Claude: found $(basename "$FOUND") but it is not a git repo — overnight work needs a branch. Noted in the inbox instead." 2>/dev/null
      else
        "$HOME/.claude/bin/sms-send.sh" "Claude: no git repo matching \"$HINT\". Format: Q <repo>: <task>" 2>/dev/null
      fi
      continue
    fi
    # Report what actually happened. Claiming success when the write failed is
    # worse than failing — you would never go looking for the missing task.
    if [ ! -x "$HOME/.claude/bin/queue.sh" ]; then
      log "Q — queue.sh missing, nothing filed"
      "$HOME/.claude/bin/sms-send.sh" "Claude: can't queue — bin/queue.sh isn't installed. Re-run install.sh. Your text is in the inbox." 2>/dev/null
      continue
    fi
    ID="$("$HOME/.claude/bin/queue.sh" add "$REPO" "$TASKTXT" --draft "$TASKTXT" 2>/dev/null | head -1 | sed 's/^queued: //')"
    if [ -z "$ID" ]; then
      log "Q — queue.sh failed for '$TASKTXT' in $REPO"
      "$HOME/.claude/bin/sms-send.sh" "Claude: couldn't queue that — see the drain log. Your text is in the inbox." 2>/dev/null
      continue
    fi
    log "Q — drafted '$TASKTXT' in $(basename "$REPO")"
    "$HOME/.claude/bin/sms-send.sh" "Claude: queued as DRAFT in $(basename "$REPO"). Won't run until you add acceptance criteria at a desk. queue.sh list" 2>/dev/null
    continue
  fi

  if [ "$VERB" = "WHEN" ] || [ "$VERB" = "LIMIT" ]; then
    ST="$HOME/.claude/.limit-state"
    if [ -f "$ST" ]; then
      U="$(cat "$ST" 2>/dev/null)"
      case "$U" in ''|*[!0-9]*) U=0 ;; esac
      if [ "$U" -gt "$(date +%s)" ]; then
        MINS=$(( (U - $(date +%s)) / 60 ))
        "$HOME/.claude/bin/sms-send.sh" "Claude: session limit resets $(date -r "$U" '+%a %H:%M') — about ${MINS} min away." 2>/dev/null
      else
        "$HOME/.claude/bin/sms-send.sh" "Claude: no active limit — last one reset $(date -r "$U" '+%a %H:%M')." 2>/dev/null
      fi
    else
      "$HOME/.claude/bin/sms-send.sh" "Claude: no limit recorded — you have not hit one since this was set up." 2>/dev/null
    fi
    continue
  fi

  if [ "$VERB" = "HELP" ] || [ "$VERB" = "?" ]; then
    "$HOME/.claude/bin/sms-send.sh" "Claude verbs: R status | KILL stop a run | Q <repo>: <task> | PAUSE [3h/2d/1w] | UNPAUSE | WHEN limit resets | HELP. Anything else goes to the inbox." 2>/dev/null
    continue
  fi

  if [ "$VERB" = "PAUSE" ] || [ "$VERB" = "MUTE" ] || [ "$VERB" = "SNOOZE" ]; then
    # Everything after the verb is the duration ("3h", "2 days", "a week", "").
    DUR_TEXT="$(printf '%s' "$BODY" | cut -d' ' -f2-)"
    [ "$DUR_TEXT" = "$BODY" ] && DUR_TEXT=""
    UNTIL="$("$HOME/.claude/bin/sms-control.sh" pause-epoch "$DUR_TEXT" 2>/dev/null)"
    if [ -n "$UNTIL" ]; then
      printf '%s' "$UNTIL" > "$HOME/.claude/.sms-pause"
      # A reset SMS may already be queued at Twilio from when the limit hit.
      # Pausing has to cancel it, or the mute is only half honoured.
      CANCELLED="$("$HOME/.claude/bin/sms-control.sh" cancel-scheduled 2>/dev/null)"
      log "PAUSE until $(date -r "$UNTIL" '+%F %H:%M')${CANCELLED:+ (cancelled $CANCELLED queued)}"
      # Include the date once the pause outlives today — "until Sun 12:12" is
      # ambiguous a week out, and the whole point is knowing when it lifts.
      if [ $(( UNTIL - $(date +%s) )) -gt 86400 ]; then
        WHEN="$(date -r "$UNTIL" '+%a %d %b %H:%M')"
      else
        WHEN="$(date -r "$UNTIL" '+%a %H:%M')"
      fi
      "$HOME/.claude/bin/sms-send.sh" "Claude: limit alerts paused until ${WHEN}.${CANCELLED:+ Cancelled $CANCELLED queued msg(s).} Text UNPAUSE to turn back on." 2>/dev/null
    else
      "$HOME/.claude/bin/sms-send.sh" "Claude: couldn't read that duration. Try: PAUSE 3h / PAUSE 2d / PAUSE a week" 2>/dev/null
    fi
    continue
  fi

  if [ "$VERB" = "UNPAUSE" ] || [ "$VERB" = "UNMUTE" ] || [ "$VERB" = "GO" ]; then
    rm -f "$HOME/.claude/.sms-pause"
    log "UNPAUSE — alerts re-enabled"
    "$HOME/.claude/bin/sms-send.sh" "Claude: limit alerts back on." 2>/dev/null
    continue
  fi

  if [ "$VERB" = "R" ] || [ "$VERB" = "RESUME" ]; then
    if [ -x "$HOME/.claude/bin/unattended.sh" ]; then
      log "R verb — starting status run"
      "$HOME/.claude/bin/unattended.sh" sms-status \
        --cwd "$HOME" --tools "Read,Grep,Glob,Bash" --max-turns 25 --timeout 600 <<'EOF'
You were triggered by the owner texting "R" (resume/status) to their Claude
bridge number. Produce a status they can read on a phone, then send it.

1. Read, if present: ~/.claude/autonomous/triage-latest.md,
   ~/.claude/autonomous/last-runs.md (tail), ~/.claude/autonomous/queue/ (ls),
   and the newest entry in ~/.claude/autonomous/sms-inbox.md.
2. Compose ONE message under 400 characters: what ran recently and its outcome,
   what is queued, and the single most useful next action. Plain text, no
   markdown, no preamble.
3. Send it:  ~/.claude/bin/sms-send.sh "<the message>"

Read-only otherwise: do not edit files, do not commit, do not start builds.
If the status files are missing, say so in the SMS rather than guessing.
EOF
    else
      "$HOME/.claude/bin/sms-send.sh" "Claude: got R, but unattended.sh is missing — note logged to the inbox instead." 2>/dev/null
    fi
    continue
  fi

  # Custom handlers: offer any non-verb message to executables in
  # SMS_HANDLER_DIR (lexical order), body as a single argument, SID in
  # TEXTME_SMS_SID, stdin from /dev/null so a handler can never eat the
  # message pipe above. Exit 0 = handled, stop offering. Anything else —
  # missing dir, non-executable entry, non-zero exit — falls through to the
  # default behaviour (the inbox append already happened). No per-handler
  # timeout: bound your own runtime; the stale-lock check is the backstop.
  HDIR="${SMS_HANDLER_DIR:-$HOME/.claude/sms-handlers}"
  if [ -d "$HDIR" ]; then
    for HANDLER in "$HDIR"/*; do
      [ -f "$HANDLER" ] && [ -x "$HANDLER" ] || continue
      if TEXTME_SMS_SID="$SID" "$HANDLER" "$BODY" < /dev/null >> "$LOG" 2>&1; then
        log "handler $(basename "$HANDLER") handled $SID"
        break
      fi
    done
  fi
done

# Keep the seen-ledger from growing forever.
if [ "$(wc -l < "$SEEN" 2>/dev/null || echo 0)" -gt 500 ]; then
  tail -250 "$SEEN" > "$SEEN.tmp" && mv "$SEEN.tmp" "$SEEN"
fi
exit 0
