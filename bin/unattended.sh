#!/usr/bin/env bash
# Run a Claude Code job with nobody watching.
#
#   unattended.sh <job-name> <<< "the prompt"
#   unattended.sh nightly-triage --cwd ~/Documents/Cairn --tools "Read,Grep,Glob,Bash" <<< "..."
#
# This is the local lane: it needs the machine awake but has full access to
# local files, unlike a cloud routine which runs on a fresh clone. Use it for
# cross-repo work (triage, backup checks) and cloud routines for per-repo work.
#
# What it guarantees:
#   - CLAUDE_UNATTENDED=1, so hooks that would block for a human stand down
#   - a bounded run: turn cap, wall-clock timeout, no interactive prompts
#   - a durable log and a one-line result that /triage surfaces
#   - never leaves the repo dirty without saying so
#
# It deliberately does NOT auto-approve dangerous tools. Read the --tools default.

set -u

JOB="${1:-unnamed}"; shift || true
CWD="$PWD"
TOOLS="Read,Grep,Glob,Bash,WebFetch,WebSearch"   # read-only by default
MAXTURNS=40
TIMEOUT=1800
MODEL=""

while [ $# -gt 0 ]; do
  case "$1" in
    --cwd)       CWD="$2"; shift 2 ;;
    --tools)     TOOLS="$2"; shift 2 ;;
    --max-turns) MAXTURNS="$2"; shift 2 ;;
    --timeout)   TIMEOUT="$2"; shift 2 ;;
    --model)     MODEL="$2"; shift 2 ;;
    *) shift ;;
  esac
done

PROMPT="$(cat)"
[ -n "$PROMPT" ] || { echo "unattended: empty prompt on stdin" >&2; exit 2; }

STAMP="$(date +%Y%m%d-%H%M%S)"
BASE="$HOME/.claude/autonomous"
LOGDIR="$BASE/logs"; mkdir -p "$LOGDIR"
LOG="$LOGDIR/$STAMP-$JOB.log"
RESULT="$BASE/last-runs.md"

cd "$CWD" 2>/dev/null || { echo "unattended: bad --cwd $CWD" >&2; exit 2; }

command -v claude >/dev/null 2>&1 || { echo "unattended: claude not on PATH" >&2; exit 127; }

# Refuse to start on a dirty tree when the job can write. An unattended run that
# mixes its changes into someone's uncommitted work leaves a diff nobody can
# separate afterwards, and that is not recoverable by rerunning.
DIRTY="$(git -C "$CWD" status --porcelain 2>/dev/null | grep -c . )"; [ -n "$DIRTY" ] || DIRTY=0
case "$TOOLS" in
  *Edit*|*Write*)
    if [ "$DIRTY" -gt 0 ]; then
      printf '%s | %s | SKIPPED: tree dirty (%s files) — refusing to mix with uncommitted work\n' \
        "$STAMP" "$JOB" "$DIRTY" >> "$RESULT"
      echo "unattended: $CWD has $DIRTY uncommitted files; skipping write-capable job" >&2
      exit 3
    fi ;;
esac

run() {
  if   command -v timeout  >/dev/null 2>&1; then timeout "$TIMEOUT" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then gtimeout "$TIMEOUT" "$@"
  else "$@"; fi
}

{
  echo "=== $JOB @ $STAMP"
  echo "=== cwd:   $CWD"
  echo "=== tools: $TOOLS   max-turns: $MAXTURNS   timeout: ${TIMEOUT}s"
  echo
} > "$LOG"

set -- claude -p "$PROMPT" \
  --allowedTools "$TOOLS" \
  --max-turns "$MAXTURNS" \
  --output-format json
[ -n "$MODEL" ] && set -- "$@" --model "$MODEL"

# CLAUDE_UNATTENDED is read by ~/.claude/hooks/* — without it the backstop
# would exit 2 telling a nonexistent human to start a pipeline, and the
# assumption audit would block the turn waiting for a conversation.
# Record the run so KILL (by SMS) or a human can stop it. Without this there is
# no way to halt an hour-long unsupervised job except physical access.
RUNDIR="$BASE/running"; mkdir -p "$RUNDIR" 2>/dev/null
PIDFILE="$RUNDIR/$JOB.pid"
cleanup_pid() { rm -f "$PIDFILE" 2>/dev/null; }
trap cleanup_pid EXIT INT TERM

CLAUDE_UNATTENDED=1 run "$@" >"$LOG.out" 2>>"$LOG" &
CHILD=$!
printf '%s\n%s\n%s\n' "$CHILD" "$JOB" "$CWD" > "$PIDFILE"
wait "$CHILD"
RC=$?
OUT="$(cat "$LOG.out" 2>/dev/null)"
rm -f "$LOG.out" 2>/dev/null
cleanup_pid
printf '%s\n' "$OUT" >> "$LOG"

# --- Summarise -------------------------------------------------------------
SUMMARY=""; COST=""
if command -v python3 >/dev/null 2>&1; then
  eval "$(printf '%s' "$OUT" | python3 -c '
import json,sys,shlex
try: d=json.load(sys.stdin)
except Exception: raise SystemExit
r=(d.get("result") or "").strip().replace("\n"," ")
print("SUMMARY=%s" % shlex.quote(r[:400]))
c=d.get("total_cost_usd")
if c is not None: print("COST=%s" % shlex.quote(f"${c:.3f}"))
' 2>/dev/null)"
fi

NOWDIRTY="$(git -C "$CWD" status --porcelain 2>/dev/null | grep -c . )"; [ -n "$NOWDIRTY" ] || NOWDIRTY=0
LEFT=""
[ "$NOWDIRTY" -gt "$DIRTY" ] && LEFT=" | LEFT $((NOWDIRTY - DIRTY)) uncommitted file(s)"

case "$RC" in
  0)   STATUS="ok" ;;
  124) STATUS="TIMEOUT after ${TIMEOUT}s" ;;
  *)   STATUS="FAILED rc=$RC" ;;
esac

printf '%s | %s | %s%s%s | %s\n' \
  "$STAMP" "$JOB" "$STATUS" "${COST:+ | $COST}" "$LEFT" "${SUMMARY:-see $LOG}" >> "$RESULT"

# Keep the log directory from growing without bound.
ls -1t "$LOGDIR"/*.log 2>/dev/null | tail -n +200 | xargs rm -f 2>/dev/null

echo "$STATUS — $LOG"
exit "$RC"
