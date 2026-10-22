#!/bin/bash
# Removes everything install.sh added. Backups made during install stay under ~/.claude/backups/.
# If install.sh backed up a file you had with the same name (it prints "backed up" when it does),
# restore it from there afterwards.
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
. "$SRC/hooks/common.sh"
PY=$(find_py) || { echo "Python 3 is required to edit settings.json safely." >&2; exit 1; }

rm -f "$DEST/rules/anthropic-practices.md"
for f in "$SRC"/agents/*.md; do rm -f "$DEST/agents/$(basename "$f")"; done
for d in "$SRC"/skills/*/; do rm -rf "${DEST:?}/skills/$(basename "$d")"; done
rm -rf "$DEST/hooks/anthropic-practices"

if [ -f "$DEST/settings.json" ]; then
  $PY "$SRC/merge-settings.py" "$DEST/settings.json" "$SRC/settings.hooks.json" \
    "$DEST/backups/anthropic-practices-uninstall-$(date +%Y%m%d-%H%M%S)" --remove
fi

echo "Removed. Backups from install are still under $DEST/backups/."
