#!/bin/bash
# Installs Anthropic's published Claude Code practices into your user-level Claude Code config,
# so they apply to every project on this machine. Works on macOS, Linux, and Windows (run from
# Git Bash, which Claude Code uses for hooks on Windows). Non-destructive:
#   - anything that would be overwritten is copied to ~/.claude/backups/anthropic-practices-<timestamp>/ first
#   - hook entries and permission rules are merged into ~/.claude/settings.json; nothing else in that
#     file is touched, and rules you already have stay where they are
#   - your existing ~/.claude/CLAUDE.md is never modified (the rules live in ~/.claude/rules/)
#   - nothing is changed at all if the guard hooks in this checkout fail a quick self-check, or if
#     settings.json is not valid JSON
#
# Usage: bash install.sh [--with-verify-gate] [--no-permissions]
#   --with-verify-gate  also installs the optional Stop hook that re-runs the project's checks
#                       before Claude is allowed to finish a turn (costs a model call per turn)
#   --no-permissions    leaves out the permission rules (settings.permissions.json and your own
#                       additions file); rules an earlier install added stay until uninstall.sh
# With a Claude Code older than 2.1.341 on PATH the permission rules still go in, with a warning.
# Permission rules for this machine only, which do not belong in a public repo, go in
# ~/.config/claude-code-practices/permissions.local.json (same shape as settings.permissions.json).
# Safe to re-run; re-run it after `git pull` to pick up updates.

set -euo pipefail

GATE=0; PERMS=1
for arg; do
  case "$arg" in
    --with-verify-gate) GATE=1 ;;
    --no-permissions)   PERMS=0 ;;
    *) echo "install.sh: unknown option: $arg" >&2
       echo "usage: bash install.sh [--with-verify-gate] [--no-permissions]" >&2
       exit 2 ;;
  esac
done

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
DEST="${DEST%/}" # with a trailing slash the same folder would look like a second install
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="$DEST/backups/anthropic-practices-$STAMP"
HOOKS="$DEST/hooks/anthropic-practices"
LOCAL_RULES="$HOME/.config/claude-code-practices/permissions.local.json"

. "$SRC/hooks/common.sh"
PY=$(find_py) || {
  echo "Python 3 is required (the Bash guard hook and the settings merge use it) and none was found." >&2
  echo "macOS: xcode-select --install   Linux: apt/dnf install python3   Windows: https://python.org or 'winget install Python.Python.3'" >&2
  exit 1
}

# The two guards are registered to block when they fail, so a broken guard would refuse every
# Bash, Read, Edit and Write call in every session until someone repairs it at a keyboard. Before
# anything is installed, each one from this checkout has to let a harmless call through (exit 0)
# and block a call it must block (exit 2). The calls are only text for the hooks to judge; nothing
# runs them. /bin/bash, as in each hook's first line, is what will run the installed copies.
smoke() { # smoke <hook> <expected-exit> <tool> <tool_input>
  local got=0 call
  call=$(printf '{"hook_event_name":"PreToolUse","tool_name":"%s","cwd":"/tmp","tool_input":%s}' "$3" "$4")
  (unset CLAUDE_HOOKS_NO_GUARD CLAUDE_HOOKS_NO_PROTECT; /bin/bash "$SRC/hooks/$1" <<< "$call") >/dev/null 2>&1 || got=$?
  if [ "$got" != "$2" ]; then
    echo "hooks/$1 failed its self-check: exit $got where exit $2 was expected (0 lets a call through, 2 blocks it)." >&2
    echo "Nothing was installed or changed. To see what is wrong: bash $SRC/test-hooks.sh" >&2
    exit 1
  fi
}
smoke guard-bash.sh    0 Bash '{"command":"ls -la"}'
smoke guard-bash.sh    2 Bash '{"command":"git reset --hard HEAD~1"}'
smoke protect-files.sh 0 Edit '{"file_path":"/tmp/project/README.md","old_string":"a","new_string":"b"}'
smoke protect-files.sh 2 Edit '{"file_path":"/tmp/project/.env","old_string":"a","new_string":"b"}'

MERGE_ARGS=()
if [ "$DEST" != "$HOME/.claude" ]; then MERGE_ARGS=(--hooks-dir "$HOOKS"); fi

# Some of what is installed depends on the Claude Code version, read once from `claude --version`
# (only its "Claude Code" line, so a warning that names another version does not count).
CLAUDE_V=""
if command -v claude >/dev/null 2>&1; then
  CLAUDE_V="$(claude --version 2>/dev/null </dev/null | grep 'Claude Code' | head -1)" || CLAUDE_V=""
fi
claude_at_least() { # claude_at_least <major> <minor> <patch>: false when older, or not found, or unreadable
  local re='([0-9]+)\.([0-9]+)\.([0-9]+)' a b c
  [[ "$CLAUDE_V" =~ $re ]] || return 1
  a=$((10#${BASH_REMATCH[1]})); b=$((10#${BASH_REMATCH[2]})); c=$((10#${BASH_REMATCH[3]}))
  if [ "$a" -ne "$1" ]; then [ "$a" -gt "$1" ]; elif [ "$b" -ne "$2" ]; then [ "$b" -gt "$2" ]; else [ "$c" -ge "$3" ]; fi
}
# "onFailure": "block" (refuse the tool call when the hook itself breaks) arrived in Claude Code
# 2.1.295. An older Claude Code, or one that cannot be asked, gets the hooks without that field.
STRIPPED=0
if ! claude_at_least 2 1 295; then STRIPPED=1; MERGE_ARGS+=(--strip-on-failure); fi
# Before 2.1.333 Grep can freeze while Read deny rules are set, and before 2.1.341 a running session
# can undo another program's edit to settings.json. The rules still go in (the stable channel can
# sit on an older build for weeks), with a warning; --no-permissions leaves them out.
WARN_OLD=0
if [ "$PERMS" = 1 ] && ! claude_at_least 2 1 341; then WARN_OLD=1; fi

FRAGMENTS=("$SRC/settings.hooks.json")
if [ "$GATE" = 1 ]; then FRAGMENTS+=("$SRC/settings.optional.verify-gate.json"); fi
if [ "$PERMS" = 1 ]; then
  FRAGMENTS+=("$SRC/settings.permissions.json")
  # your own additions go last, so a "!" carve-out in them can narrow one of the repo's rules
  if [ -f "$LOCAL_RULES" ]; then FRAGMENTS+=("$LOCAL_RULES"); fi
fi
# "${a[@]+"${a[@]}"}" rather than "${a[@]}": macOS ships bash 3.2, where expanding an empty
# array under `set -u` is an "unbound variable" error.
merge() { # merge [extra flags]: all the fragments in one go, so settings.json is backed up and written once
  $PY "$SRC/merge-settings.py" "$DEST/settings.json" "$BACKUP" "${FRAGMENTS[@]}" "${MERGE_ARGS[@]+"${MERGE_ARGS[@]}"}" "$@"
}
# A dry run of the merge, so a settings.json that is not valid JSON or a fragment that cannot be
# merged stops the install here, before any file is copied.
merge --check >/dev/null

mkdir -p "$DEST/rules" "$DEST/agents" "$DEST/skills" "$HOOKS"

# A live session may run a guard at any moment, and a guard that cannot run blocks. So a file is
# never rewritten in place: the new copy is written next to it, made executable if it is a hook,
# and renamed over the old one in one step. An unchanged file is left alone.
copy() { # copy <src> <dest>; back up <dest> first if it exists and differs
  local s="$1" d="$2" rel
  rel="${d#"$DEST"/}"
  if [ -e "$d" ] && cmp -s "$s" "$d"; then echo "  unchanged  $rel"; return; fi
  if [ -e "$d" ]; then
    mkdir -p "$BACKUP/$(dirname "$rel")"
    cp -p "$d" "$BACKUP/$rel"
    echo "  backed up  $rel"
  fi
  cp -p "$s" "$d.new.$$"
  case "$d" in "$HOOKS"/*) chmod 755 "$d.new.$$" ;; esac
  mv -f "$d.new.$$" "$d"
  echo "  installed  $rel"
}

# Files first, settings second: settings.json must never point at a script that is not there yet.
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
if [ "$STRIPPED" = 1 ]; then
  echo "  note: \"onFailure\": \"block\" is left out of the hooks, because no Claude Code 2.1.295 or later was found on PATH; a guard that breaks will not block. Update Claude Code and re-run install.sh."
fi
if [ "$WARN_OLD" = 1 ]; then
  echo "  warning: no Claude Code 2.1.341 or later was found on PATH. On older versions Grep can freeze while Read deny rules are set (press Esc; re-run with --no-permissions if it keeps happening), and a running session can undo this edit to settings.json, so check /permissions in a new session afterwards."
fi
merge

if [ -d "$BACKUP" ]; then echo "Backups of replaced files: $BACKUP"; fi

cat <<EOF

Done. Start a new Claude Code session and check that it took:
  /context      shows rules/anthropic-practices.md under Memory files
  /hooks        shows PreToolUse, PostToolUse, SessionStart, Notification entries
  /permissions  shows the deny and ask rules (unless you used --no-permissions)
  /agents       lists reviewer and security-reviewer
  type /        offers /spec-interview, /fix-issue, /done, /learn
Sessions already open: hooks, skills, and agents load live; the rules file loads on /clear or next session.
Self-test the guard hooks any time:  bash $SRC/test-hooks.sh
Self-test the installer:             bash $SRC/test-install.sh
Update later:                        cd $SRC && git pull --ff-only && bash install.sh
Rules for this machine only:         $LOCAL_RULES, then re-run install.sh
What the installer added:            $DEST/anthropic-practices.manifest.json (uninstall.sh reads it)
Phone pushes when Claude needs you:  see README.md (Pushover)
Undo everything:                     bash $SRC/uninstall.sh
EOF
