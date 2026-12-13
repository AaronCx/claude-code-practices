#!/bin/bash
# Removes everything install.sh added. Backups made during install stay under ~/.claude/backups/.
# If install.sh backed up a file you had with the same name (it prints "backed up" when it does),
# restore it from there afterwards.
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
DEST="${DEST%/}" # the same spelling install.sh uses, so the hooks it registered are recognised
HOOKS="$DEST/hooks/anthropic-practices"
. "$SRC/hooks/common.sh"
PY=$(find_py) || { echo "Python 3 is required to edit settings.json safely." >&2; exit 1; }

# Settings first, files second. The hooks and the permission rules recorded in the manifest come
# out of settings.json before any script is deleted, so an uninstall that stops halfway never
# leaves settings.json pointing at guard scripts that are gone (a guard that cannot run blocks
# every tool call it covers). If settings.json cannot be edited, nothing is deleted.
MERGE_ARGS=()
if [ "$DEST" != "$HOME/.claude" ]; then MERGE_ARGS=(--hooks-dir "$HOOKS"); fi
if [ -f "$DEST/settings.json" ]; then
  # "${a[@]+"${a[@]}"}" rather than "${a[@]}": macOS ships bash 3.2, where expanding an empty
  # array under `set -u` is an "unbound variable" error.
  $PY "$SRC/merge-settings.py" "$DEST/settings.json" "$DEST/backups/anthropic-practices-uninstall-$(date +%Y%m%d-%H%M%S)" \
    --remove "${MERGE_ARGS[@]+"${MERGE_ARGS[@]}"}"
fi

rm -f "$DEST/rules/anthropic-practices.md"
for f in "$SRC"/agents/*.md; do rm -f "$DEST/agents/$(basename "$f")"; done
for d in "$SRC"/skills/*/; do rm -rf "${DEST:?}/skills/$(basename "$d")"; done
rm -f "$DEST/anthropic-practices.manifest.json"

# Before Claude Code 2.1.341 a running session can write its old copy of settings.json back over
# this edit, which would register the guards again. If they were deleted, every tool call they
# cover would then be blocked with no way out from inside the session. So below that version (or
# when the version cannot be read) the hook scripts are replaced with stubs that allow everything,
# and the folder is left for you to delete once every session has been restarted.
CLAUDE_V=""
if command -v claude >/dev/null 2>&1; then
  CLAUDE_V="$(claude --version 2>/dev/null </dev/null | grep 'Claude Code' | head -1)" || CLAUDE_V=""
fi
claude_at_least() { # same check as install.sh
  local re='([0-9]+)\.([0-9]+)\.([0-9]+)' a b c
  [[ "$CLAUDE_V" =~ $re ]] || return 1
  a=$((10#${BASH_REMATCH[1]})); b=$((10#${BASH_REMATCH[2]})); c=$((10#${BASH_REMATCH[3]}))
  if [ "$a" -ne "$1" ]; then [ "$a" -gt "$1" ]; elif [ "$b" -ne "$2" ]; then [ "$b" -gt "$2" ]; else [ "$c" -ge "$3" ]; fi
}
if [ -d "$HOOKS" ] && ! claude_at_least 2 1 341; then
  for f in "$HOOKS"/*; do
    [ -f "$f" ] || continue
    printf '#!/bin/bash\n# Left by uninstall.sh: allows everything. Delete this folder once every session has restarted.\nexit 0\n' > "$f.stub.$$"
    chmod 755 "$f.stub.$$" && mv -f "$f.stub.$$" "$f"
  done
  echo "Removed. The hook scripts in $HOOKS are now stubs that allow everything,"
  echo "because this Claude Code version can put its old settings back. Delete that folder once every session has restarted."
else
  rm -rf "$HOOKS"
  echo "Removed."
fi
echo "Backups from install are still under $DEST/backups/."
