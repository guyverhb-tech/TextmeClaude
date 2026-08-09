#!/usr/bin/env bash
# Work queued while awake, for an agent to pick up while you're not.
#
#   queue.sh add <repo-path> "<title>"     # opens $EDITOR on a spec template
#   queue.sh add <repo-path> "<title>" --from-stdin   # spec on stdin
#   queue.sh list                          # what's waiting
#   queue.sh next                          # path of the item that would run next
#   queue.sh show <id>
#   queue.sh rm <id>
#   queue.sh done <id> [outcome]           # move to done/, with a note
#
# One file per task under ~/.claude/autonomous/queue/. Plain markdown, so you can
# edit them by hand. Order is oldest-first — this is a queue, not a priority list;
# if something matters more, remove and re-add it.

set -u
BASE="$HOME/.claude/autonomous"
Q="$BASE/queue"; DONE="$BASE/queue-done"
mkdir -p "$Q" "$DONE"

CMD="${1:-list}"; shift 2>/dev/null || true

case "$CMD" in
add)
  REPO="${1:-}"; TITLE="${2:-}"; shift 2 2>/dev/null || true
  [ -n "$REPO" ] && [ -n "$TITLE" ] || { echo "usage: queue.sh add <repo-path> \"<title>\"" >&2; exit 2; }
  REPO="${REPO/#\~/$HOME}"
  REPO="$(cd "$REPO" 2>/dev/null && pwd)" || { echo "no such directory: $REPO" >&2; exit 2; }
  git -C "$REPO" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || { echo "not a git repo: $REPO — overnight work needs a branch and a PR" >&2; exit 2; }

  ID="$(date +%Y%m%d-%H%M%S)-$(printf '%s' "$TITLE" | tr '[:upper:]' '[:lower:]' \
        | tr -cs 'a-z0-9' '-' | sed 's/^-*//; s/-*$//' | cut -c1-40)"
  F="$Q/$ID.md"

  DRAFT=0
  case "${1:-}" in --from-stdin) SPEC="$(cat)" ;; --draft) DRAFT=1; SPEC="${2:-}" ;; *) SPEC="" ;; esac

  cat > "$F" <<EOF
---
repo: $REPO
title: $TITLE
created: $(date '+%F %T %Z')${DRAFT:+
draft: $([ "$DRAFT" = 1 ] && echo true || echo false)}
max_turns: 60
timeout: 3600
---

## Goal
${SPEC:-<What must be true when this is done. One or two sentences, no implementation detail.>}

## Scope
**In:**
- <specific>

**Out:**
- <things a reasonable reader would assume are included but aren't>

## Acceptance
<How the agent knows it worked — the command to run, the behaviour to observe.
It cannot ask you, so this has to be checkable without you.>

## Context
<Files to start from, the pattern to follow, anything non-obvious. Paths help a lot.>

## If blocked
<What to do if it can't finish: which assumption to take, or stop and report.
Default is stop and report — say so if you want something else.>
EOF
  echo "queued: $ID"
  echo "  $F"
  if [ -z "$SPEC" ] && [ -n "${EDITOR:-}" ]; then "$EDITOR" "$F"; fi
  echo
  echo "A vague spec is worse than an empty queue — it burns a whole reset window"
  echo "on the wrong thing. Fill in Acceptance especially; nobody can be asked at 3am."
  ;;

list)
  n=0
  for f in "$Q"/*.md; do
    [ -f "$f" ] || continue
    n=$((n+1))
    id="$(basename "$f" .md)"
    title="$(sed -n 's/^title: //p' "$f" | head -1)"
    repo="$(basename "$(sed -n 's/^repo: //p' "$f" | head -1)")"
    mark=""; grep -q '^draft: true' "$f" 2>/dev/null && mark="[draft] "
    printf '  %-2s %-46s %-22s %s\n' "$n" "${mark}${title:0:44}" "$repo" "$id"
  done
  [ "$n" = 0 ] && echo "  (queue empty)"
  d="$(ls -1 "$DONE"/*.md 2>/dev/null | wc -l | tr -d ' ')"
  echo
  echo "  $n waiting, $d completed"
  ;;

next)
  f="$(ls -1 "$Q"/*.md 2>/dev/null | head -1)"
  [ -n "$f" ] && printf '%s\n' "$f" || exit 1
  ;;

show)
  ID="${1:-}"; [ -n "$ID" ] || { echo "usage: queue.sh show <id>" >&2; exit 2; }
  cat "$Q/$ID.md" 2>/dev/null || { echo "no such item: $ID" >&2; exit 2; }
  ;;

rm)
  ID="${1:-}"; [ -n "$ID" ] || { echo "usage: queue.sh rm <id>" >&2; exit 2; }
  rm -f "$Q/$ID.md" && echo "removed $ID"
  ;;

done)
  ID="${1:-}"; OUT="${2:-completed}"
  [ -n "$ID" ] || { echo "usage: queue.sh done <id> [outcome]" >&2; exit 2; }
  [ -f "$Q/$ID.md" ] || { echo "no such item: $ID" >&2; exit 2; }
  printf '\n---\noutcome: %s\nfinished: %s\n' "$OUT" "$(date '+%F %T %Z')" >> "$Q/$ID.md"
  mv "$Q/$ID.md" "$DONE/$ID.md"
  echo "done: $ID ($OUT)"
  ;;

*) echo "usage: queue.sh {add|list|next|show|rm|done}" >&2; exit 2 ;;
esac
