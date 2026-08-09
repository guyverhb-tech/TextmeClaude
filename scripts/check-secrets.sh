#!/usr/bin/env bash
# Refuse to let a credential reach git history.
#
#   scripts/check-secrets.sh          # scan what git would commit
#   scripts/check-secrets.sh --all    # scan every file, tracked or not
#
# Run it before every push. Wire it as a pre-commit hook with:
#   ln -sf ../../scripts/check-secrets.sh .git/hooks/pre-commit
#
# The specific trap this exists for: `webhook/api/sms.js` is gitignored because
# it embeds the live capability token — but a base64 copy of it under another
# name is the same secret and would sail straight past that rule.

set -u
cd "$(dirname "$0")/.." || exit 2
MODE="${1:-}"
FAIL=0

if [ "$MODE" = "--all" ]; then
  FILES="$(find . -type f -not -path './.git/*' -not -path './node_modules/*')"
else
  FILES="$( { git diff --cached --name-only 2>/dev/null
              git ls-files 2>/dev/null
              git ls-files --others --exclude-standard 2>/dev/null; } | sort -u )"
fi

flag() { printf '  LEAK  %-46s %s\n' "$1" "$2"; FAIL=1; }

for f in $FILES; do
  [ -f "$f" ] || continue
  case "$f" in *.png|*.jpg|*.gif|*.ico|*.pdf) continue ;; esac

  # Twilio identifiers. AC/MG/PN/SM + 32 hex is unambiguous.
  grep -qE '\b(AC|MG|PN|SM)[0-9a-f]{32}\b' "$f" 2>/dev/null && flag "$f" "Twilio SID"

  # Twilio auth tokens are 32 hex. Only flag near an assignment to avoid
  # tripping on every sha-looking string in prose.
  grep -qiE '(auth_?token|api_?key|secret)[[:space:]]*[=:][[:space:]]*["'\'']?[0-9a-f]{32}' "$f" 2>/dev/null \
    && flag "$f" "credential assignment"

  # Real phone numbers, excluding the reserved fiction ranges:
  #   +1555xxxxxxx (NANP fiction), +447700900xxx (Ofcom drama)
  if grep -qE '\+[1-9][0-9]{9,14}' "$f" 2>/dev/null; then
    REAL="$(grep -oE '\+[1-9][0-9]{9,14}' "$f" | grep -vE '^\+1555|^\+447700900|^\+15551234567' | head -1)"
    [ -n "$REAL" ] && flag "$f" "phone number ${REAL:0:6}…"
  fi

  # Base64 blobs. 80 chars is enough to hide a token, and the real-world
  # case that motivated this was a 4KB base64 copy of the generated webhook.
  if grep -qE '^[A-Za-z0-9+/]{80,}={0,2}$' "$f" 2>/dev/null; then
    DEC="$(python3 -c "
import base64,sys
try: sys.stdout.write(base64.b64decode(open(sys.argv[1]).read().strip()).decode('utf-8','replace'))
except Exception: pass" "$f" 2>/dev/null)"
    printf '%s' "$DEC" | grep -qE '\b(AC|MG)[0-9a-f]{32}\b|TOKEN[[:space:]]*=[[:space:]]*["'\''][A-Za-z0-9_-]{16,}' \
      && flag "$f" "base64 blob decoding to a secret"
  fi

  # Absolute home paths leak a username and break portability.
  grep -qE '/Users/[a-z]+/|/home/[a-z]+/' "$f" 2>/dev/null && flag "$f" "absolute home path"
done

echo
if [ "$FAIL" = 0 ]; then
  echo "check-secrets: clean"
else
  echo "check-secrets: FAILED — do not commit."
  echo "If a hit is a false positive, use a reserved fiction number (+15551234567"
  echo "or +447700900123) or a placeholder like ACxxxxxxxx… instead."
fi
exit "$FAIL"
