#!/bin/bash
# Installs Anthropic's published Claude Code practices into your user-level Claude Code config,
# so they apply to every project on this machine. Works on macOS, Linux, and Windows (run from
# Git Bash, which Claude Code uses for hooks on Windows). Non-destructive:
#   - anything that would be overwritten is copied to ~/.claude/backups/anthropic-practices-<timestamp>/ first
#   - hook entries are merged into ~/.claude/settings.json; nothing else in that file is touched
#   - your existing ~/.claude/CLAUDE.md is never modified (the rules live in ~/.claude/rules/)
#
# Usage: bash install.sh [--with-verify-gate]
#   --with-verify-gate  also installs the optional Stop hook that re-runs the project's checks
#                       before Claude is allowed to finish a turn (costs a model call per turn)
# Safe to re-run; re-run it after `git pull` to pick up updates.

set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="$DEST/backups/anthropic-practices-$STAMP"
HOOKS="$DEST/hooks/anthropic-practices"

. "$SRC/hooks/common.sh"
PY=$(find_py) || {
  echo "Python 3 is required (the Bash guard hook and the settings merge use it) and none was found." >&2
  echo "macOS: xcode-select --install   Linux: apt/dnf install python3   Windows: https://python.org or 'winget install Python.Python.3'" >&2
  exit 1
}

mkdir -p "$DEST/rules" "$DEST/agents" "$DEST/skills" "$HOOKS"

copy() { # copy <src> <dest>; back up <dest> first if it exists and differs
  local s="$1" d="$2" rel
  rel="${d#"$DEST"/}"
  if [ -e "$d" ] && ! cmp -s "$s" "$d"; then
    mkdir -p "$BACKUP/$(dirname "$rel")"
    cp -p "$d" "$BACKUP/$rel"
    echo "  backed up  $rel"
  fi
  cp -p "$s" "$d"
  echo "  installed  $rel"
}

echo "Installing into $DEST (python: $PY)"
echo "rules:"
copy "$SRC/rules/anthropic-practices.md" "$DEST/rules/anthropic-practices.md"
echo "agents:"
for f in "$SRC"/agents/*.md; do copy "$f" "$DEST/agents/$(basename "$f")"; done
echo "skills:"
for d in "$SRC"/skills/*/; do
  n="$(basename "$d")"
  mkdir -p "$DEST/skills/$n"
  copy "$d/SKILL.md" "$DEST/skills/$n/SKILL.md"
done
echo "hooks:"
for f in "$SRC"/hooks/*; do [ -f "$f" ] || continue; copy "$f" "$HOOKS/$(basename "$f")"; done
chmod +x "$HOOKS"/*.sh "$HOOKS"/*.py 2>/dev/null || true

echo "settings:"
MERGE_ARGS=()
if [ "$DEST" != "$HOME/.claude" ]; then MERGE_ARGS=(--hooks-dir "$HOOKS"); fi
# "${a[@]+"${a[@]}"}" rather than "${a[@]}": macOS ships bash 3.2, where expanding an empty
# array under `set -u` is an "unbound variable" error.
$PY "$SRC/merge-settings.py" "$DEST/settings.json" "$SRC/settings.hooks.json" "$BACKUP" "${MERGE_ARGS[@]+"${MERGE_ARGS[@]}"}"
if [ "${1:-}" = "--with-verify-gate" ]; then
  $PY "$SRC/merge-settings.py" "$DEST/settings.json" "$SRC/settings.optional.verify-gate.json" "$BACKUP" "${MERGE_ARGS[@]+"${MERGE_ARGS[@]}"}"
fi

if [ -d "$BACKUP" ]; then echo "Backups of replaced files: $BACKUP"; fi

cat <<EOF

Done. Start a new Claude Code session and check that it took:
  /context   shows rules/anthropic-practices.md under Memory files
  /hooks     shows PreToolUse, PostToolUse, SessionStart, Notification entries
  /agents    lists reviewer and security-reviewer
  type /     offers /spec-interview, /fix-issue, /done, /learn
Sessions already open: hooks, skills, and agents load live; the rules file loads on /clear or next session.
Self-test the guard hooks any time:  bash $SRC/test-hooks.sh
Update later:                        cd $SRC && git pull --ff-only && bash install.sh
Phone pushes when Claude needs you:  see README.md (Pushover)
Undo everything:                     bash $SRC/uninstall.sh
EOF
