#!/bin/bash
# Runs install.sh, uninstall.sh and merge-settings.py against throwaway home folders and checks
# what they leave behind. Everything is written under one mktemp folder; the real ~/.claude is
# never touched, and the last check proves it. Run from anywhere: bash test-install.sh
set -u
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SRC/hooks/common.sh"
PY=$(find_py) || { echo "python not found; cannot run tests"; exit 1; }
pass=0; fail=0

checksum() { if [ -e "$1" ]; then cksum < "$1"; else echo absent; fi; }
REAL="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
REAL_BEFORE="$(checksum "$REAL/settings.json") $(checksum "$REAL/anthropic-practices.manifest.json")"
# names, sizes and times only, of what an install writes; no file is read. Not ls -a, and not all of
# backups/: a running Claude Code rotates its own files there.
real_dirs() { ls -l "$REAL/hooks/anthropic-practices" "$REAL/rules" "$REAL/agents" 2>/dev/null; ls -ld "$REAL"/backups/anthropic-practices-* 2>/dev/null; }
REAL_DIRS_BEFORE=$(real_dirs)

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# A scratch copy of this checkout, so a test can swap in a broken hook or an edited fragment.
R="$T/repo"; mkdir "$R"
cp -R "$SRC/agents" "$SRC/hooks" "$SRC/rules" "$SRC/skills" "$SRC/install.sh" "$SRC/uninstall.sh" \
      "$SRC/merge-settings.py" "$SRC"/settings.*.json "$R/"
variant() { cp -R "$R" "$T/$1"; echo "$T/$1"; } # variant <name>: one more copy to edit; prints its path

# install.sh asks `claude --version`, and the hooks look for Python. Both come from stand-ins on a
# PATH with no real claude on it, so these tests never start Claude Code.
PATH_NO_CLAUDE=""
IFS=: read -ra dirs <<< "$PATH"
for d in "${dirs[@]}"; do
  if [ -n "$d" ] && [ ! -e "$d/claude" ] && [ ! -e "$d/claude.exe" ] && [ ! -e "$d/claude.cmd" ]; then
    PATH_NO_CLAUDE="${PATH_NO_CLAUDE:+$PATH_NO_CLAUDE:}$d"
  fi
done
PYARGS=""; if [ "$PY" != "${PY%% *}" ]; then PYARGS="${PY#* }"; fi # "py -3" on Windows
mkdir "$T/py"
printf '#!/bin/bash\nexec "%s" %s "$@"\n' "$(command -v "${PY%% *}")" "$PYARGS" > "$T/py/python3"
chmod +x "$T/py/python3"
if PATH="$T/py:$PATH_NO_CLAUDE" command -v claude >/dev/null 2>&1; then
  echo "a real claude is still on the test PATH; not running"; exit 1
fi
claude_says() { # claude_says <name> <text>: a stand-in claude in $T/<name> that prints the text
  mkdir "$T/$1"; printf '#!/bin/bash\necho "%s"\n' "$2" > "$T/$1/claude"; chmod +x "$T/$1/claude"
}
claude_says claude-new "2.1.341 (Claude Code)"
claude_says claude-old "2.1.294 (Claude Code)"
claude_says claude-odd "claude: something went wrong"
claude_says claude-340 "2.1.340 (Claude Code)"
# a warning line naming some other version comes first; only the Claude Code line counts
mkdir "$T/claude-noisy"; printf '#!/bin/bash\necho "warning: Node 18.20.1 is old"\necho "2.1.200 (Claude Code)"\n' > "$T/claude-noisy/claude"; chmod +x "$T/claude-noisy/claude"

inside() { case "$1" in "$T"/*) ;; *) echo "refusing a path outside $T: $1" >&2; exit 9 ;; esac; }
CLAUDE_DIR="$T/claude-new" # where run() finds claude; empty for "not installed"
CFG=""                     # a custom CLAUDE_CONFIG_DIR for run(); empty for the default
run() { # run <home> <script> [args...]: the only way this file starts install.sh or uninstall.sh
  local h="$1" s="$2" path="$T/py:$PATH_NO_CLAUDE"; shift 2
  inside "$h"; inside "$s"
  [ -z "$CLAUDE_DIR" ] || path="$CLAUDE_DIR:$path"
  if [ -n "$CFG" ]; then
    inside "$CFG"
    env HOME="$h" CLAUDE_CONFIG_DIR="$CFG" PATH="$path" /bin/bash "$s" "$@"
  else
    env -u CLAUDE_CONFIG_DIR HOME="$h" PATH="$path" /bin/bash "$s" "$@"
  fi
}
merge() { inside "$1"; inside "$2"; "$T/py/python3" "$R/merge-settings.py" "$@"; } # merge <settings> <backup dir> <fragment...> [flags]

check() { # check <what> <command...>: passes when the command succeeds
  local what="$1" out; shift
  if out=$("$@" 2>&1); then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $what${out:+ ($(printf '%s' "$out" | tail -1))}"; fi
}
not()   { ! "$@"; }
says()  { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; } # says <text> <part of it>
mode()  { ls -ld "$1" | cut -c1-10; }
inode() { ls -i "$1" | awk '{print $1}'; }
# snap <dir>: every path under it and every file's checksum. Taken of the config folder, not the
# whole home: Apple's /usr/bin/python3 keeps its bytecode cache under ~/Library.
snap()  { (cd "$1" || exit; find . -type f -exec cksum {} + | sort; find . | sort); }

# q <json file> <python expression> [args...]: true or false about the file (d) and the args (a).
q() { "$T/py/python3" "$T/q.py" "$@"; }
cat > "$T/q.py" <<'PY'
import json, sys

DEFAULT = "$HOME/.claude/hooks/anthropic-practices"

def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)

def handlers(d):
    """(event, matcher, handler) for every hook handler in a settings object or a fragment."""
    return [(e, g.get("matcher"), h) for e, gs in (d.get("hooks") or {}).items() for g in gs for h in g.get("hooks", [])]

def key(h):
    return h.get("command") or h.get("prompt") or ""

def installed(d, fragment, hooks_dir=DEFAULT, strip=False):
    """Each handler of the fragment is registered exactly once, with the fragment's event, matcher and options."""
    want = []
    for e, m, h in handlers(load(fragment)):
        h = dict(h)
        if "command" in h:
            h["command"] = h["command"].replace(DEFAULT, hooks_dir)
        if strip:
            h.pop("onFailure", None)
        want.append((e, m, h))
    have = handlers(d)
    return bool(want) and all([x for x in have if key(x[2]) == key(w[2])] == [w] for w in want)

def own_hooks(d, *fragments):
    """The hooks object without the handlers of the given fragments: what belongs to the user."""
    theirs = {key(h) for f in fragments for _, _, h in handlers(load(f))}
    out = {}
    for e, gs in (d.get("hooks") or {}).items():
        groups = [dict(g, hooks=[h for h in g["hooks"] if key(h) not in theirs]) for g in gs]
        groups = [g for g in groups if g["hooks"]]
        if groups:
            out[e] = groups
    return out

def count(d, text):
    """How many handlers have this text in their command or prompt."""
    return sum(1 for _, _, h in handlers(d) if text in key(h))

def command(d, script):
    """The one registered command that runs this script."""
    found = [key(h) for _, _, h in handlers(d) if key(h).endswith("/" + script + '"')]
    return found[0] if len(found) == 1 else sys.exit("%d commands for %s" % (len(found), script))

def with_on_failure(d):
    """The fragment with "onFailure": "block" on every PreToolUse command handler."""
    for g in d["hooks"]["PreToolUse"]:
        for h in g["hooks"]:
            h["onFailure"] = "block"
    return json.dumps(d, indent=2)

d, a = load(sys.argv[1]), sys.argv[3:]
result = eval(sys.argv[2])
if isinstance(result, str):
    print(result)
elif not result:
    sys.exit(1)
PY

# Sample tool calls, as data for the hooks to judge. Nothing runs the commands in them.
call() { printf '{"hook_event_name":"PreToolUse","tool_name":"%s","cwd":"/tmp","tool_input":%s}' "$1" "$2"; }
BASH_OK=$(call Bash '{"command":"ls -la"}')
BASH_NO=$(call Bash '{"command":"git reset --hard HEAD~1"}')
EDIT_OK=$(call Edit '{"file_path":"/tmp/project/README.md","old_string":"a","new_string":"b"}')
EDIT_NO=$(call Edit '{"file_path":"/tmp/project/.env","old_string":"a","new_string":"b"}')
fires() { # fires <expected exit> <home> <settings> <script> <payload>: run a registered command the way Claude Code does
  local cmd got
  inside "$2"
  cmd=$(q "$3" 'command(d, a[0])' "$4") || { echo "$cmd"; return 1; }
  printf '%s' "$5" | env -u CLAUDE_CONFIG_DIR -u CLAUDE_HOOKS_NO_GUARD -u CLAUDE_HOOKS_NO_PROTECT HOME="$2" PATH="$T/py:$PATH_NO_CLAUDE" /bin/sh -c "$cmd" >/dev/null 2>&1
  got=$?
  [ "$got" = "$1" ] || { echo "exit $got from $cmd"; return 1; }
}

# The settings.json an install of the previous version left behind (old matchers, no onFailure, and
# the doubled protect-files group the old merge produced), with a user's own entries around it:
# a group of their own, a handler of their own inside the bundle's Bash group, and two hooks whose
# paths only resemble the bundle's.
old_layout() { cat <<'JSON'
{
  "model": "opus",
  "note": "café",
  "permissions": {"allow": ["Bash(ls *)"], "deny": ["Read(/my/own/**)"], "ask": ["Bash(my-tool *)"]},
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "\"$HOME/bin/my-audit.sh\""}]},
      {"matcher": "Edit|Write", "hooks": [{"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices/protect-files.sh\""}]},
      {"matcher": "Bash", "hooks": [
        {"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices/guard-bash.sh\""},
        {"type": "command", "command": "\"$HOME/bin/my-own-log.sh\""}]},
      {"matcher": "Edit|Write|NotebookEdit", "hooks": [{"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices/protect-files.sh\""}]}
    ],
    "PostToolUse": [
      {"matcher": "Edit|Write", "hooks": [{"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices/format-on-edit.sh\"", "timeout": 60}]},
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "\"$HOME/code/anthropic-practices-notes/log.sh\""}]},
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices-old/guard-bash.sh\""}]}
    ],
    "SessionStart": [
      {"matcher": "compact", "hooks": [{"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices/reground.sh\""}]}
    ],
    "Notification": [
      {"matcher": "permission_prompt|idle_prompt", "hooks": [{"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices/notify.sh\"", "timeout": 10}]}
    ]
  }
}
JSON
}
users_own() { cat <<'JSON'
{
  "model": "opus",
  "note": "café",
  "permissions": {"allow": ["Bash(ls *)"], "deny": ["Read(/my/own/**)"], "ask": ["Bash(my-tool *)"]},
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "\"$HOME/bin/my-audit.sh\""}]},
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "\"$HOME/bin/my-own-log.sh\""}]}
    ],
    "PostToolUse": [
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "\"$HOME/code/anthropic-practices-notes/log.sh\""}]},
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices-old/guard-bash.sh\""}]}
    ]
  }
}
JSON
}
users_own > "$T/own.json"

# --- fresh install into an empty home
H="$T/fresh"; S="$H/.claude/settings.json"; MAN="$H/.claude/anthropic-practices.manifest.json"; mkdir "$H"
out=$(run "$H" "$R/install.sh" 2>&1); rc=$?
check "fresh: exit 0" [ "$rc" = 0 ]
check "fresh: every hook registered once, as settings.hooks.json has it" q "$S" 'installed(d, a[0])' "$R/settings.hooks.json"
check "fresh: no verify gate unless asked" q "$S" '"Stop" not in d["hooks"]'
check "fresh: the permission rules are the fragment's, in its order" q "$S" 'd["permissions"] == load(a[0])["permissions"]' "$R/settings.permissions.json"
check "fresh: the manifest records every rule as added by the bundle" q "$MAN" \
  'd["rules"] == {"settings.permissions.json": {k: v for k, v in load(a[0])["permissions"].items() if v}}' "$R/settings.permissions.json"
check "fresh: rules, agents and skills copied" [ -f "$H/.claude/rules/anthropic-practices.md" -a -f "$H/.claude/agents/reviewer.md" -a -f "$H/.claude/skills/done/SKILL.md" ]
check "fresh: hook scripts executable" [ -x "$H/.claude/hooks/anthropic-practices/guard-bash.sh" -a -x "$H/.claude/hooks/anthropic-practices/protect-files.sh" ]
check "fresh: nothing to back up" [ ! -e "$H/.claude/backups" ]
check "fresh: the registered Bash guard lets a harmless command through" fires 0 "$H" "$S" guard-bash.sh "$BASH_OK"
check "fresh: the registered Bash guard blocks" fires 2 "$H" "$S" guard-bash.sh "$BASH_NO"
check "fresh: the registered file guard lets a harmless edit through" fires 0 "$H" "$S" protect-files.sh "$EDIT_OK"
check "fresh: the registered file guard blocks" fires 2 "$H" "$S" protect-files.sh "$EDIT_NO"

# --- a second install changes nothing
cp "$S" "$T/fresh.settings"; cp "$MAN" "$T/fresh.manifest"; ino=$(inode "$S"); gino=$(inode "$H/.claude/hooks/anthropic-practices/guard-bash.sh")
out=$(run "$H" "$R/install.sh" 2>&1); rc=$?
check "second install: an unchanged hook script is not rewritten" [ "$(inode "$H/.claude/hooks/anthropic-practices/guard-bash.sh")" = "$gino" ]
check "second install: exit 0" [ "$rc" = 0 ]
check "second install: settings.json byte for byte the same" cmp -s "$S" "$T/fresh.settings"
check "second install: settings.json not rewritten" [ "$(inode "$S")" = "$ino" ]
check "second install: manifest the same" cmp -s "$MAN" "$T/fresh.manifest"
check "second install: no backup" [ ! -e "$H/.claude/backups" ]
check "second install: no temp file left" [ -z "$(find "$H" -name '*.tmp')" ]

# --- a source hook that gives the wrong verdict stops the install before anything changes
V=$(variant repo-open-guard); printf '#!/bin/bash\nexit 0\n' > "$V/hooks/guard-bash.sh"
before=$(snap "$H/.claude")
out=$(run "$H" "$V/install.sh" 2>&1); rc=$?
check "guard that blocks nothing: install refused" [ "$rc" != 0 ]
check "guard that blocks nothing: the message names the hook" says "$out" "guard-bash.sh"
check "guard that blocks nothing: existing install untouched" [ "$(snap "$H/.claude")" = "$before" ]
V=$(variant repo-crashing-guard); printf '#!/bin/bash\nexit 1\n' > "$V/hooks/protect-files.sh"
E="$T/broken"; mkdir "$E"
out=$(run "$E" "$V/install.sh" 2>&1); rc=$?
check "file guard that crashes: install refused" [ "$rc" != 0 ]
check "file guard that crashes: the message names the hook" says "$out" "protect-files.sh"
check "file guard that crashes: nothing installed" [ ! -e "$E/.claude" ]
# the session's own switches that turn the guards off must not make the self-check fail
E="$T/switches"; mkdir "$E"
out=$(CLAUDE_HOOKS_NO_GUARD=1 CLAUDE_HOOKS_NO_PROTECT=1 run "$E" "$R/install.sh" 2>&1); rc=$?
check "guards switched off in the environment: still installs" [ "$rc" = 0 ]

# --- a re-install that stops halfway through the hooks never leaves a registered guard unrunnable
# (the guards block when they cannot run). Every hook differs, and cp fails on notify.sh.
V=$(variant repo-v2); for f in "$V"/hooks/*; do printf '# v2\n' >> "$f"; done
mkdir "$T/cp-fails"; cp "$T/claude-new/claude" "$T/cp-fails/claude"
printf '#!/bin/bash\ncase "$*" in *notify.sh*) exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$T/cp-fails/cp"; chmod +x "$T/cp-fails/cp"
E="$T/torn"; mkdir "$E"; run "$E" "$R/install.sh" >/dev/null 2>&1
out=$(CLAUDE_DIR="$T/cp-fails" run "$E" "$V/install.sh" 2>&1); rc=$?
check "re-install that fails in the hooks copy: exit not 0" [ "$rc" != 0 ]
check "re-install that fails in the hooks copy: every installed script still executable" \
  [ -z "$(find "$E/.claude/hooks/anthropic-practices" -type f \( -name '*.sh' -o -name '*.py' \) ! -perm -u+x)" ]
check "re-install that fails in the hooks copy: the registered Bash guard still answers" fires 0 "$E" "$E/.claude/settings.json" guard-bash.sh "$BASH_OK"
check "re-install that fails in the hooks copy: the copies made are whole" cmp -s "$V/hooks/guard-bash.sh" "$E/.claude/hooks/anthropic-practices/guard-bash.sh"

# --- uninstall on Claude Code before 2.1.341: a session may put the old settings back, so the hook
# scripts become allow-everything stubs instead of disappearing
HO="$T/uninstall-old"; mkdir "$HO"
run "$HO" "$R/install.sh" >/dev/null 2>&1
out=$(CLAUDE_DIR="$T/claude-340" run "$HO" "$R/uninstall.sh" 2>&1); rc=$?
check "old-version uninstall: exit 0" [ "$rc" = 0 ]
check "old-version uninstall: settings.json is empty again" q "$HO/.claude/settings.json" 'd == {}'
check "old-version uninstall: guards are executable stubs" [ -x "$HO/.claude/hooks/anthropic-practices/guard-bash.sh" -a -x "$HO/.claude/hooks/anthropic-practices/protect-files.sh" ]
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"x"}}' | "$HO/.claude/hooks/anthropic-practices/guard-bash.sh" >/dev/null 2>&1; rc=$?
check "old-version uninstall: a stub allows the call" [ "$rc" = 0 ]
check "old-version uninstall: says to delete the folder later" says "$out" "Delete that folder once every session has restarted"

# --- uninstall after a fresh install leaves nothing of the bundle
out=$(run "$H" "$R/uninstall.sh" 2>&1); rc=$?
check "fresh uninstall: exit 0" [ "$rc" = 0 ]
check "fresh uninstall: settings.json is empty again" q "$S" 'd == {}'
check "fresh uninstall: files and manifest gone" [ ! -e "$H/.claude/hooks/anthropic-practices" -a ! -e "$H/.claude/rules/anthropic-practices.md" -a ! -e "$MAN" ]

# --- upgrade from the previous layout
H="$T/upgrade"; S="$H/.claude/settings.json"; mkdir -p "$H/.claude"
old_layout > "$S"; cp "$S" "$T/old.json"
out=$(run "$H" "$R/install.sh" 2>&1); rc=$?
check "upgrade: exit 0" [ "$rc" = 0 ]
check "upgrade: every bundle hook once, in the fragment's shape" q "$S" 'installed(d, a[0])' "$R/settings.hooks.json"
check "upgrade: the user's own hooks intact" q "$S" 'own_hooks(d, a[0]) == load(a[1])["hooks"]' "$R/settings.hooks.json" "$T/own.json"
check "upgrade: other settings intact" q "$S" 'all(d[k] == load(a[0])[k] for k in ("model", "note"))' "$T/own.json"
check "upgrade: non-ASCII text not rewritten" grep -q 'café' "$S"
check "upgrade: the user's rules first and in place, then the fragment's" q "$S" \
  'all(d["permissions"][k] == u[k] + f.get(k, []) for u, f in [(load(a[0])["permissions"], load(a[1])["permissions"])] for k in ("deny", "ask"))' \
  "$T/own.json" "$R/settings.permissions.json"
check "upgrade: allow rules untouched" q "$S" 'd["permissions"]["allow"] == ["Bash(ls *)"]'
check "upgrade: the old file is in the backup" cmp -s "$H"/.claude/backups/*/settings.json "$T/old.json"
cp "$S" "$T/upgrade.settings"
out=$(run "$H" "$R/install.sh" 2>&1)
check "upgrade: installing again changes nothing" cmp -s "$S" "$T/upgrade.settings"
out=$(run "$H" "$R/uninstall.sh" 2>&1); rc=$?
check "uninstall: exit 0" [ "$rc" = 0 ]
check "uninstall: exactly the user's own settings are left" q "$S" 'd == load(a[0])' "$T/own.json"
check "uninstall: files and manifest gone" [ ! -e "$H/.claude/hooks/anthropic-practices" -a ! -e "$H/.claude/anthropic-practices.manifest.json" ]

# --- merge-settings.py on its own: a changed matcher and changed options replace the old entry
M="$T/merge"; mkdir "$M"; old_layout > "$M/settings.json"
cat > "$M/new.json" <<'JSON'
{"hooks": {
  "PreToolUse": [
    {"matcher": "Read|Edit|Write|NotebookEdit", "hooks": [{"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices/protect-files.sh\"", "onFailure": "block"}]},
    {"matcher": "Bash", "hooks": [{"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices/guard-bash.sh\"", "onFailure": "block"}]}
  ],
  "PostToolUse": [{"matcher": "Edit|Write", "hooks": [{"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices/format-on-edit.sh\"", "timeout": 15}]}],
  "Notification": [{"matcher": "permission_prompt", "hooks": [{"type": "command", "command": "\"$HOME/.claude/hooks/anthropic-practices/notify.sh\"", "timeout": 10}]}]
}}
JSON
out=$(merge "$M/settings.json" "$M/backup" "$M/new.json" 2>&1); rc=$?
check "merge: exit 0" [ "$rc" = 0 ]
check "merge: the new shape, once each" q "$M/settings.json" 'installed(d, a[0])' "$M/new.json"
check "merge: says what it replaced" says "$out" "0 added, 4 replaced, 0 left alone"
check "merge: a script the fragment does not name is left registered" q "$M/settings.json" 'count(d, "anthropic-practices/reground.sh") == 1'
check "merge: the user's own hooks intact" q "$M/settings.json" 'own_hooks(d, a[0]) == dict(load(a[1])["hooks"], SessionStart=load(a[2])["hooks"]["SessionStart"])' "$M/new.json" "$T/own.json" "$T/old.json"
check "merge: the bundle's groups stay where the first of them was" q "$M/settings.json" '[len(g["hooks"]) for g in d["hooks"]["PreToolUse"]] == [1, 1, 1, 1] and "my-audit" in d["hooks"]["PreToolUse"][0]["hooks"][0]["command"] and "my-own-log" in d["hooks"]["PreToolUse"][3]["hooks"][0]["command"]'
check "merge: the file as it was is in the backup folder" cmp -s "$M/backup/settings.json" "$T/old.json"
ino=$(inode "$M/settings.json")
out=$(merge "$M/settings.json" "$M/backup2" "$M/new.json" 2>&1)
check "merge again: nothing written, no backup" [ "$(inode "$M/settings.json")" = "$ino" -a ! -e "$M/backup2" ]
check "merge again: says so" says "$out" "0 added, 0 replaced, 4 left alone"
out=$(merge "$M/settings.json" "$M/backup2" "$M/new.json" --check --strip-on-failure 2>&1)
check "--check: reports and writes nothing" [ "$(inode "$M/settings.json")" = "$ino" -a ! -e "$M/backup2" ]
check "--check: says what would be replaced" says "$out" "0 added, 2 replaced, 2 left alone"
out=$(merge "$M/settings.json" "$M/backup2" "$M/new.json" --strip-on-failure 2>&1)
check "--strip-on-failure: the field is taken out of an existing install" q "$M/settings.json" 'installed(d, a[0], strip=True)' "$M/new.json"
# the optional gate: merged twice it is there once, a plain hooks merge keeps it, --remove takes it out
merge "$M/settings.json" "$M/b" "$M/new.json" "$R/settings.optional.verify-gate.json" >/dev/null 2>&1
merge "$M/settings.json" "$M/b" "$R/settings.optional.verify-gate.json" >/dev/null 2>&1
merge "$M/settings.json" "$M/b" "$M/new.json" >/dev/null 2>&1
check "gate: merged twice, registered once, kept by a hooks merge" q "$M/settings.json" 'installed(d, a[0]) and installed(d, a[1])' "$R/settings.optional.verify-gate.json" "$M/new.json"
cp "$M/settings.json" "$M/before"
for bad in "--no-such-flag" "--hooks-dir"; do
  out=$(merge "$M/settings.json" "$M/b" "$M/new.json" $bad 2>&1); rc=$?
  check "merge $bad: refused, nothing changed" [ "$rc" != 0 -a "$(checksum "$M/settings.json")" = "$(checksum "$M/before")" ]
done
for body in '[]' '{"hooks": []}' '{"hooks": {"PreToolUse": {}}}' '{"permissions": []}'; do
  printf '%s\n' "$body" > "$M/odd.json"
  out=$(merge "$M/odd.json" "$M/b" "$M/new.json" "$R/settings.permissions.json" 2>&1); rc=$?
  check "merge into $body: refused, nothing changed" [ "$rc" != 0 -a "$(cat "$M/odd.json")" = "$body" ]
  check "merge into $body: a plain message, no traceback" not says "$out" "Traceback"
done
out=$(merge "$M/settings.json" "$M/b" "$M/new.json" --remove 2>&1); rc1=$?
out=$(merge "$M/settings.json" "$M/b" 2>&1); rc2=$?
check "--remove with a fragment, or neither: refused, nothing changed" [ "$rc1" != 0 -a "$rc2" != 0 -a "$(checksum "$M/settings.json")" = "$(checksum "$M/before")" ]
out=$(merge "$M/settings.json" "$M/b" --remove 2>&1); rc=$?
check "--remove: exit 0" [ "$rc" = 0 ]
# reground.sh is still registered here although new.json never named it, as a script retired by a
# later version would be: --remove must not leave it pointing into a folder uninstall deletes
check "--remove: every hook into the hooks folder and the gate are out, everything else stays" q "$M/settings.json" \
  'd["hooks"] == load(a[0])["hooks"]' "$T/own.json"

# --- merge-settings.py on its own: permission rules
P="$T/perm"; mkdir "$P"
rules() { printf '{"permissions": {"deny": %s, "ask": %s}}\n' "$1" "$2"; } # rules <deny list> <ask list>
printf '%s\n' '{"permissions": {"allow": ["Bash(ls *)"], "deny": ["Read(/my/own/**)", "Read(~/.ssh/**)"]}}' > "$P/settings.json"
cp "$P/settings.json" "$P/original"
rules '["Read(.env.*)", "Read(!.env.example)", "Read(~/.ssh/**)", "Edit(~/.claude/hooks/**)"]' '["Bash(git push *)", "Bash(sudo *)"]' > "$P/rules.json"
out=$(merge "$P/settings.json" "$P/backup" "$P/rules.json" 2>&1)
check "rules: the user's stay in place, the missing ones follow in the fragment's order, none twice" q "$P/settings.json" \
  'd["permissions"] == {"allow": ["Bash(ls *)"], "deny": ["Read(/my/own/**)", "Read(~/.ssh/**)", "Read(.env.*)", "Read(!.env.example)", "Edit(~/.claude/hooks/**)"], "ask": ["Bash(git push *)", "Bash(sudo *)"]}'
check "rules: the manifest records only what was added, and the list it created" q "$P/anthropic-practices.manifest.json" \
  'd == {"created": ["permissions.ask"], "rules": {"rules.json": {"deny": ["Read(.env.*)", "Read(!.env.example)", "Edit(~/.claude/hooks/**)"], "ask": ["Bash(git push *)", "Bash(sudo *)"]}}}'
check "rules: says what it did" says "$out" "5 added, 1 already there, 0 removed"
ino=$(inode "$P/settings.json")
merge "$P/settings.json" "$P/backup2" "$P/rules.json" >/dev/null 2>&1
check "rules again: nothing written, no backup" [ "$(inode "$P/settings.json")" = "$ino" -a ! -e "$P/backup2" ]
# the next version of the fragment drops three rules (one of them the user's own) and adds a
# carve-out; a second fragment is merged in the same run
rules '["Read(.env.*)", "Read(!.env.example)", "Read(!.env.sample)"]' '["Bash(git push *)"]' > "$P/rules.json"
printf '%s\n' '{"permissions": {"ask": ["Bash(local-tool *)"]}}' > "$P/local.json"
cp "$P/settings.json" "$P/v1"
out=$(merge "$P/settings.json" "$P/backup3" "$P/rules.json" "$P/local.json" 2>&1)
check "rules: a dropped rule goes if the bundle added it and stays if the user had it" q "$P/settings.json" \
  'd["permissions"] == {"allow": ["Bash(ls *)"], "deny": ["Read(/my/own/**)", "Read(~/.ssh/**)", "Read(.env.*)", "Read(!.env.example)", "Read(!.env.sample)"], "ask": ["Bash(git push *)", "Bash(local-tool *)"]}'
check "rules: says what it removed" says "$out" "1 added, 3 already there, 2 removed"
check "rules: the manifest is keyed by fragment file name" q "$P/anthropic-practices.manifest.json" \
  'd["rules"] == {"rules.json": {"deny": ["Read(.env.*)", "Read(!.env.example)", "Read(!.env.sample)"], "ask": ["Bash(git push *)"]}, "local.json": {"ask": ["Bash(local-tool *)"]}}'
check "rules: two fragments in one run, one backup of the file as it was" cmp -s "$P/backup3/settings.json" "$P/v1"
# a fragment whose lists were emptied takes its earlier rules back out
printf '%s\n' '{"permissions": {}}' > "$P/local.json"
merge "$P/settings.json" "$P/backup4" "$P/rules.json" "$P/local.json" >/dev/null 2>&1
check "rules: an emptied fragment retires what it added" q "$P/settings.json" 'd["permissions"]["ask"] == ["Bash(git push *)"]'
cp "$P/settings.json" "$P/before"; cp "$P/anthropic-practices.manifest.json" "$P/manifest.before"
for bad in '{"permissions": {"allow": ["Bash(*)"]}}' '{"permissions": {"deny": [], "defaultMode": "bypassPermissions"}}' '{"env": {"A": "b"}}' '{"permissions": {"deny": [7]}}'; do
  printf '%s\n' "$bad" > "$P/bad.json"
  out=$(merge "$P/settings.json" "$P/backup5" "$P/rules.json" "$P/bad.json" 2>&1); rc=$?
  check "fragment $bad: refused, nothing changed" [ "$rc" != 0 -a "$(checksum "$P/settings.json")" = "$(checksum "$P/before")" -a "$(checksum "$P/anthropic-practices.manifest.json")" = "$(checksum "$P/manifest.before")" ]
done
out=$(merge "$P/settings.json" "$P/backup6" --remove 2>&1)
check "rules --remove: exactly what the user had is left" q "$P/settings.json" 'd == load(a[0])' "$P/original"
check "rules --remove: the manifest is gone" [ ! -e "$P/anthropic-practices.manifest.json" ]
# a "!" carve-out the user already has, but before the rule it narrows, does nothing there; the
# bundle's own copy goes after the rule, and --remove takes out that copy, not the user's
mkdir "$P/c"; printf '%s\n' '{"permissions": {"deny": ["Read(!.env.example)"]}}' > "$P/c/settings.json"; cp "$P/c/settings.json" "$P/c/original"
rules '["Read(.env.*)", "Read(!.env.example)"]' '[]' > "$P/c/rules.json"
merge "$P/c/settings.json" "$P/c/b" "$P/c/rules.json" >/dev/null 2>&1
check "carve-out before its rule: the bundle's copy follows the rule" q "$P/c/settings.json" \
  'd["permissions"]["deny"] == ["Read(!.env.example)", "Read(.env.*)", "Read(!.env.example)"]'
ino=$(inode "$P/c/settings.json"); merge "$P/c/settings.json" "$P/c/b2" "$P/c/rules.json" >/dev/null 2>&1
check "carve-out before its rule: merging again changes nothing" [ "$(inode "$P/c/settings.json")" = "$ino" ]
merge "$P/c/settings.json" "$P/c/b3" --remove >/dev/null 2>&1
check "carve-out before its rule: --remove leaves the user's own copy" q "$P/c/settings.json" 'd == load(a[0])' "$P/c/original"
# ...while a carve-out the user has after the rule is theirs and is not repeated
printf '%s\n' '{"permissions": {"deny": ["Read(.env.*)", "Read(!.env.example)"]}}' > "$P/c/settings.json"
out=$(merge "$P/c/settings.json" "$P/c/b4" "$P/c/rules.json" 2>&1)
check "carve-out after its rule: already there" says "$out" "0 added, 2 already there"
# a list and a permissions object the bundle created go away with its last rule
mkdir "$P/e"; printf '{"model": "x"}\n' > "$P/e/settings.json"
merge "$P/e/settings.json" "$P/e/b" "$P/rules.json" >/dev/null 2>&1
check "rules: lists and the permissions object are created when missing" q "$P/e/anthropic-practices.manifest.json" 'sorted(d["created"]) == ["permissions", "permissions.ask", "permissions.deny"]'
merge "$P/e/settings.json" "$P/e/b" --remove >/dev/null 2>&1
check "rules --remove: a permissions object the bundle created is removed" q "$P/e/settings.json" 'd == {"model": "x"}'
# a run that stopped between writing the manifest and writing the settings leaves a manifest that
# claims too much; the next run puts that right
printf '%s\n' '{"created": ["permissions", "permissions.deny"], "rules": {"rules.json": {"deny": ["Read(.env.*)", "Read(never-written)"]}}}' > "$P/e/anthropic-practices.manifest.json"
merge "$P/e/settings.json" "$P/e/b" "$P/rules.json" >/dev/null 2>&1
check "manifest that claims too much: the rules are all there afterwards" q "$P/e/settings.json" 'd["permissions"] == load(a[0])["permissions"]' "$P/rules.json"
check "manifest that claims too much: it records what is there" q "$P/e/anthropic-practices.manifest.json" 'd["rules"] == {"rules.json": load(a[0])["permissions"]}' "$P/rules.json"
merge "$P/e/settings.json" "$P/e/b" --remove >/dev/null 2>&1
check "manifest that claims too much: --remove still leaves only the user's settings" q "$P/e/settings.json" 'd == {"model": "x"}'

# --- the same through install.sh: the local additions file, a dropped rule, --no-permissions
V=$(variant repo-rules)
rules '["Read(.env.*)", "Read(!.env.example)", "Edit(~/.claude/hooks/**)"]' '["Bash(git push *)", "Bash(sudo *)"]' > "$V/settings.permissions.json"
H="$T/rules"; S="$H/.claude/settings.json"; LOCAL="$H/.config/claude-code-practices/permissions.local.json"
mkdir -p "$H/.claude" "$H/.config/claude-code-practices"
printf '%s\n' '{"permissions": {"deny": ["Read(/my/own/**)"]}}' > "$S"
printf '%s\n' '{"permissions": {"deny": ["Read(~/local-secret/**)"], "ask": ["Bash(local-tool *)"]}}' > "$LOCAL"
out=$(run "$H" "$V/install.sh" 2>&1); rc=$?
check "local additions: exit 0" [ "$rc" = 0 ]
check "local additions: merged after the repo's rules" q "$S" \
  'd["permissions"] == {"deny": ["Read(/my/own/**)", "Read(.env.*)", "Read(!.env.example)", "Edit(~/.claude/hooks/**)", "Read(~/local-secret/**)"], "ask": ["Bash(git push *)", "Bash(sudo *)", "Bash(local-tool *)"]}'
rules '["Read(.env.*)", "Read(!.env.example)"]' '["Bash(git push *)"]' > "$V/settings.permissions.json"
out=$(run "$H" "$V/install.sh" 2>&1)
check "dropped rule: removed by the next install, the user's and the local ones kept" q "$S" \
  'd["permissions"] == {"deny": ["Read(/my/own/**)", "Read(.env.*)", "Read(!.env.example)", "Read(~/local-secret/**)"], "ask": ["Bash(git push *)", "Bash(local-tool *)"]}'
cp "$S" "$T/rules.settings"
out=$(run "$H" "$V/install.sh" --no-permissions 2>&1)
check "--no-permissions on an existing install: rules left as they are" cmp -s "$S" "$T/rules.settings"
printf '%s\n' '{"permissions": {"allow": ["Bash(*)"]}}' > "$LOCAL"
before=$(snap "$H/.claude")
out=$(run "$H" "$V/install.sh" 2>&1); rc=$?
check "local additions with an allow list: install refused" [ "$rc" != 0 ]
check "local additions with an allow list: says why" says "$out" "allow"
check "local additions with an allow list: nothing changed" [ "$(snap "$H/.claude")" = "$before" ]
out=$(run "$H" "$V/uninstall.sh" 2>&1)
check "uninstall: only the user's own rule is left" q "$S" 'd == {"permissions": {"deny": ["Read(/my/own/**)"]}}'
check "uninstall: the local additions file is the user's and stays" [ -f "$LOCAL" ]

H="$T/noperm"; S="$H/.claude/settings.json"; mkdir -p "$H/.config/claude-code-practices"
printf '%s\n' '{"permissions": {"ask": ["Bash(local-tool *)"]}}' > "$H/.config/claude-code-practices/permissions.local.json"
out=$(run "$H" "$R/install.sh" --no-permissions 2>&1); rc=$?
check "--no-permissions: exit 0" [ "$rc" = 0 ]
check "--no-permissions: hooks installed, no rules, no manifest" q "$S" 'installed(d, a[0]) and "permissions" not in d' "$R/settings.hooks.json"
check "--no-permissions: no manifest" [ ! -e "$H/.claude/anthropic-practices.manifest.json" ]

# --- flags: any order, unknown ones refused
H="$T/flags1"; mkdir "$H"; out=$(run "$H" "$R/install.sh" --with-verify-gate --no-permissions 2>&1); rc1=$?
E="$T/flags2"; mkdir "$E"; out=$(run "$E" "$R/install.sh" --no-permissions --with-verify-gate 2>&1); rc2=$?
check "flags: both orders exit 0" [ "$rc1" = 0 -a "$rc2" = 0 ]
check "flags: both orders give the same settings" cmp -s "$H/.claude/settings.json" "$E/.claude/settings.json"
check "flags: gate in, rules out" q "$H/.claude/settings.json" 'installed(d, a[0]) and "permissions" not in d' "$R/settings.optional.verify-gate.json"
E="$T/flags3"; mkdir "$E"; out=$(run "$E" "$R/install.sh" --with-verify-gate --verbose 2>&1); rc=$?
check "unknown flag: refused" [ "$rc" != 0 ]
check "unknown flag: named in the message" says "$out" "--verbose"
check "unknown flag: nothing installed" [ ! -e "$E/.claude" ]

# --- the verify gate survives a plain re-install and is never doubled
H="$T/gate"; S="$H/.claude/settings.json"; mkdir "$H"
out=$(run "$H" "$R/install.sh" --with-verify-gate 2>&1)
check "gate: installed" q "$S" 'installed(d, a[0]) and installed(d, a[1])' "$R/settings.optional.verify-gate.json" "$R/settings.hooks.json"
cp "$S" "$T/gate.settings"
out=$(run "$H" "$R/install.sh" 2>&1)
check "gate: still there after a plain re-install" cmp -s "$S" "$T/gate.settings"
out=$(run "$H" "$R/install.sh" --with-verify-gate 2>&1)
check "gate: not doubled by asking again" cmp -s "$S" "$T/gate.settings"
out=$(run "$H" "$R/uninstall.sh" 2>&1)
check "gate: removed by uninstall" q "$S" 'd == {}'

# --- the settings file itself: mode, symlink, invalid JSON
printf x > "$T/probe"; chmod 600 "$T/probe"
if [ "$(mode "$T/probe")" = "-rw-------" ]; then # skipped where the file system does not keep modes (Git Bash)
  for m in 600 644; do
    H="$T/mode-$m"; S="$H/.claude/settings.json"; mkdir -p "$H/.claude"
    printf '{"model": "x"}\n' > "$S"; chmod "$m" "$S"; want=$(mode "$S")
    out=$(run "$H" "$R/install.sh" 2>&1)
    check "mode $m: kept" [ "$(mode "$S")" = "$want" ]
    check "mode $m: the backup copy has it too" [ "$(mode "$H"/.claude/backups/*/settings.json)" = "$want" ]
  done
fi
H="$T/link"; S="$H/.claude/settings.json"; mkdir -p "$H/.claude" "$H/dotfiles"; printf '{"model": "x"}\n' > "$H/dotfiles/settings.json"
ln -s "$H/dotfiles/settings.json" "$S" 2>/dev/null
if [ -L "$S" ]; then # skipped where symlinks are not available (Git Bash without the privilege)
  out=$(run "$H" "$R/install.sh" 2>&1)
  check "symlink: settings.json is still a symlink" [ -L "$S" ]
  check "symlink: written through to the real file" q "$H/dotfiles/settings.json" 'installed(d, a[0]) and d["model"] == "x"' "$R/settings.hooks.json"
  check "symlink: no temp file left on either side" [ -z "$(find "$H" -name '*.tmp')" ]
fi
H="$T/invalid"; S="$H/.claude/settings.json"; mkdir -p "$H/.claude"; printf '{"model": "x",}\n' > "$S"
before=$(snap "$H/.claude")
out=$(run "$H" "$R/install.sh" 2>&1); rc=$?
check "invalid JSON: install refused" [ "$rc" != 0 ]
check "invalid JSON: says why" says "$out" "not valid JSON"
check "invalid JSON: nothing changed, no file copied" [ "$(snap "$H/.claude")" = "$before" ]
# and on uninstall: the settings come out before any file is deleted, so a refusal deletes nothing
H="$T/invalid2"; S="$H/.claude/settings.json"; mkdir "$H"
out=$(run "$H" "$R/install.sh" 2>&1); printf '{"model": "x",}\n' > "$S"
before=$(snap "$H/.claude")
out=$(run "$H" "$R/uninstall.sh" 2>&1); rc=$?
check "invalid JSON: uninstall refused" [ "$rc" != 0 ]
check "invalid JSON: uninstall deleted nothing" [ "$(snap "$H/.claude")" = "$before" ]
# a manifest left behind without a settings.json still goes
E="$T/stale"; mkdir -p "$E/.claude"; printf '{"created": ["permissions"]}\n' > "$E/.claude/anthropic-practices.manifest.json"
out=$(run "$E" "$R/uninstall.sh" 2>&1); rc=$?
check "uninstall with no settings.json: exit 0, manifest deleted" [ "$rc" = 0 -a ! -e "$E/.claude/anthropic-practices.manifest.json" ]

# --- a home folder with a space in its name
H="$T/home with space"; S="$H/.claude/settings.json"; mkdir "$H"
out=$(run "$H" "$R/install.sh" 2>&1); rc=$?
check "space in home: exit 0" [ "$rc" = 0 ]
check "space in home: hooks registered" q "$S" 'installed(d, a[0])' "$R/settings.hooks.json"
check "space in home: the registered Bash guard runs and blocks" fires 2 "$H" "$S" guard-bash.sh "$BASH_NO"
check "space in home: the registered file guard runs and allows" fires 0 "$H" "$S" protect-files.sh "$EDIT_OK"
out=$(run "$H" "$R/uninstall.sh" 2>&1); rc=$?
check "space in home: uninstall leaves empty settings" [ "$rc" = 0 -a "$(q "$S" 'str(d)')" = "{}" ]

# --- a custom CLAUDE_CONFIG_DIR (with a space as well)
H="$T/custom"; C="$H/my config"; S="$C/settings.json"; mkdir "$H"
out=$(CFG="$C" run "$H" "$R/install.sh" 2>&1); rc=$?
check "custom config dir: exit 0" [ "$rc" = 0 ]
check "custom config dir: hooks point into it" q "$S" 'installed(d, a[0], a[1])' "$R/settings.hooks.json" "$C/hooks/anthropic-practices"
check "custom config dir: the registered Bash guard runs and blocks" fires 2 "$H" "$S" guard-bash.sh "$BASH_NO"
check "custom config dir: the registered file guard runs and blocks" fires 2 "$H" "$S" protect-files.sh "$EDIT_NO"
check "custom config dir: manifest next to its settings, nothing in ~/.claude" [ -f "$C/anthropic-practices.manifest.json" -a ! -e "$H/.claude" ]
cp "$S" "$T/custom.settings"
out=$(CFG="$C/" run "$H" "$R/install.sh" 2>&1)
check "custom config dir: a trailing slash is the same install" cmp -s "$S" "$T/custom.settings"
out=$(CFG="$C" run "$H" "$R/uninstall.sh" 2>&1); rc=$?
check "custom config dir: uninstall takes the hooks out" [ "$rc" = 0 -a "$(q "$S" 'str(d)')" = "{}" ]
E="$T/quote"; mkdir "$E"
out=$(CFG="$E/we\"ird" run "$E" "$R/install.sh" 2>&1); rc=$?
check "config dir that cannot be quoted in a hook command: refused, nothing changed" [ "$rc" != 0 -a ! -e "$E/we\"ird" ]

# --- "onFailure" is only registered on a Claude Code that knows it (2.1.295 or later)
V=$(variant repo-on-failure); q "$R/settings.hooks.json" 'with_on_failure(d)' > "$V/settings.hooks.json"
H="$T/version"; S="$H/.claude/settings.json"; mkdir "$H"
out=$(CLAUDE_DIR="$T/claude-old" run "$H" "$V/install.sh" 2>&1); rc=$?
check "old claude: exit 0" [ "$rc" = 0 ]
check "old claude: onFailure left out" q "$S" 'installed(d, a[0], strip=True)' "$V/settings.hooks.json"
check "old claude: one line says so" [ "$(printf '%s\n' "$out" | grep -c onFailure)" = 1 ]
out=$(run "$H" "$V/install.sh" 2>&1)
check "new claude: onFailure reaches the existing install" q "$S" 'installed(d, a[0]) and count(d, "guard-bash.sh") == 1' "$V/settings.hooks.json"
check "new claude: no line about it" not says "$out" "onFailure"
for v in "2.1.295:keep" "2.2.0:keep" "3.0.1:keep" "2.1.99:strip" "2.0.400:strip" "1.9.999:strip"; do
  claude_says "claude-${v%%:*}" "${v%%:*} (Claude Code)"
  H="$T/version-${v%%:*}"; mkdir "$H"
  out=$(CLAUDE_DIR="$T/claude-${v%%:*}" run "$H" "$V/install.sh" --no-permissions 2>&1)
  if [ "${v##*:}" = keep ]; then
    check "claude ${v%%:*}: onFailure kept" q "$H/.claude/settings.json" 'installed(d, a[0])' "$V/settings.hooks.json"
  else
    check "claude ${v%%:*}: onFailure left out" q "$H/.claude/settings.json" 'installed(d, a[0], strip=True)' "$V/settings.hooks.json"
  fi
done
H="$T/version-none"; mkdir "$H"
out=$(CLAUDE_DIR="" run "$H" "$V/install.sh" --no-permissions 2>&1); rc=$?
check "no claude on PATH: installs, onFailure left out, says so" [ "$rc" = 0 -a "$(printf '%s\n' "$out" | grep -c onFailure)" = 1 ]
check "no claude on PATH: onFailure left out" q "$H/.claude/settings.json" 'installed(d, a[0], strip=True)' "$V/settings.hooks.json"
H="$T/version-odd"; mkdir "$H"
out=$(CLAUDE_DIR="$T/claude-odd" run "$H" "$V/install.sh" --no-permissions 2>&1)
check "claude with an unreadable version: onFailure left out" q "$H/.claude/settings.json" 'installed(d, a[0], strip=True)' "$V/settings.hooks.json"
H="$T/version-noisy"; mkdir "$H"
out=$(CLAUDE_DIR="$T/claude-noisy" run "$H" "$V/install.sh" --no-permissions 2>&1)
check "a warning line with another version first: only the Claude Code line counts" q "$H/.claude/settings.json" 'installed(d, a[0], strip=True)' "$V/settings.hooks.json"

# --- before 2.1.341 the permission rules still go in, with one warning line (before 2.1.333 Grep can
# freeze while Read deny rules are set; before 2.1.341 a running session can undo this edit)
for v in "claude-340:2.1.340" "claude-old:2.1.294" "none:no claude"; do
  H="$T/rules-${v%%:*}"; mkdir "$H"; dir="$T/${v%%:*}"; [ "${v%%:*}" != none ] || dir=""
  out=$(CLAUDE_DIR="$dir" run "$H" "$R/install.sh" 2>&1); rc=$?
  check "${v#*:}: installs" [ "$rc" = 0 ]
  check "${v#*:}: hooks and permission rules both in" q "$H/.claude/settings.json" 'd["permissions"] == load(a[0])["permissions"] and "hooks" in d' "$R/settings.permissions.json"
  check "${v#*:}: manifest written" [ -e "$H/.claude/anthropic-practices.manifest.json" ]
  check "${v#*:}: one warning line" [ "$(printf '%s\n' "$out" | grep -c 'warning: no Claude Code 2.1.341')" = 1 ]
done
H="$T/rules-old-off"; mkdir "$H"
out=$(CLAUDE_DIR="$T/claude-340" run "$H" "$R/install.sh" --no-permissions 2>&1)
check "2.1.340 with --no-permissions: no rules, no warning" [ "$(q "$H/.claude/settings.json" 'str("permissions" in d)')" = False ]
check "2.1.340 with --no-permissions: says nothing" not says "$out" "warning: no Claude Code 2.1.341"
H="$T/rules-341"; mkdir "$H"
out=$(run "$H" "$R/install.sh" 2>&1)
check "2.1.341: permission rules merged" [ "$(q "$H/.claude/settings.json" 'str("permissions" in d)')" = True ]
check "2.1.341: no warning" not says "$out" "warning: no Claude Code 2.1.341"

# --- the real config was never touched
check "the real settings.json and manifest are as they were" [ "$(checksum "$REAL/settings.json") $(checksum "$REAL/anthropic-practices.manifest.json")" = "$REAL_BEFORE" ]
check "the real hooks, rules, agents and backups folders are as they were" [ "$(real_dirs)" = "$REAL_DIRS_BEFORE" ]

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
