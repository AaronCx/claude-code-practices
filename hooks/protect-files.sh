#!/bin/bash
# PreToolUse hook (matcher: Read|Edit|Write|NotebookEdit), user scope.
# Keeps Claude's file tools away from secrets. The writing tools (Edit, Write, NotebookEdit) are
# also kept away from signing profiles, git internals, generated lockfiles, and Claude Code's own
# user-level settings and guard hooks. Reading is blocked for secrets only.
# Every check runs on the path as given and on the path with symlinks resolved, and ignores case
# (macOS and Windows volumes do), so .ENV or a link to .env gets the same answer as .env.
# Exit 2 = blocked; the reason on stderr is shown to Claude. Exit 0 = no opinion.
# Bash commands are not affected, so package managers can still rewrite lockfiles.
# Set CLAUDE_HOOKS_NO_PROTECT=1 before starting Claude Code to turn this off.

[ -n "${CLAUDE_HOOKS_NO_PROTECT:-}" ] && exit 0
OFF="The user can start Claude Code with CLAUDE_HOOKS_NO_PROTECT=1 to switch this guard off."
deny() { echo "Blocked by protect-files.sh: $1" >&2; exit 2; }
COMMON="$(dirname "${BASH_SOURCE[0]}")/common.sh"
[ -f "$COMMON" ] || deny "$COMMON is missing, so the path was not checked. Run install.sh again. $OFF"
. "$COMMON"
shopt -s nocasematch

INPUT=$(cat)
CFG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"   # the user-level Claude Code config directory
TOOL="" FILE="" REAL="" CFG_REAL=""
if PY=$(find_py); then
  # One Python call reads the payload once and prints, one per line: the tool name, the path as
  # given (file_path, or notebook_path for NotebookEdit), that path with symlinks resolved (a
  # relative path against the payload's cwd; realpath copes with a file that does not exist yet),
  # and the resolved config directory. A payload it cannot read blocks: no path, no verdict.
  PARSED=$(printf '%s' "$INPUT" | $PY -c '
import json, os, sys
try:
    data = json.loads(sys.stdin.buffer.read().decode("utf-8-sig", "replace"))
    tool_input = data.get("tool_input") or {}
    path = tool_input.get("file_path")
    if path is None:
        path = tool_input.get("notebook_path")
    cwd = data.get("cwd")
    real = os.path.realpath(os.path.join(cwd if isinstance(cwd, str) else "", os.path.expanduser(path))) if path else ""
    fields = [str(data.get("tool_name") or ""), path or "", real, os.path.realpath(sys.argv[1])]
    sys.stdout.buffer.write("".join(" ".join(f.splitlines()) + "\n" for f in fields).encode("utf-8", "replace"))
except Exception:
    sys.exit(3)
' "$CFG") || deny "the hook input could not be read, so the path was not checked. $OFF"
  { IFS= read -r TOOL; IFS= read -r FILE; IFS= read -r REAL; IFS= read -r CFG_REAL; } <<EOF
$PARSED
EOF
else
  # No Python: pull the fields out with grep. Symlinks are not resolved on this route.
  TOOL=$(printf '%s' "$INPUT" | json_str tool_name)
  FILE=$(printf '%s' "$INPUT" | json_str file_path)
  [ -n "$FILE" ] || FILE=$(printf '%s' "$INPUT" | json_str notebook_path)
fi
[ -n "$FILE" ] || exit 0   # this tool call names no file

CFG="${CFG//\\//}"; CFG="${CFG%/}"
while [[ $CFG == *//* ]]; do CFG="${CFG//\/\///}"; done   # HOME=/h/ gives /h//.claude, and no realpath tidies it without Python
CFG_REAL="${CFG_REAL//\\//}"; CFG_REAL="${CFG_REAL:-$CFG}"
if [ "$TOOL" = Read ]; then ENV_ADVICE="Read .env.example for the variable names, or ask the user which value matters."
else ENV_ADVICE="Edit .env.example and tell the user which variable to set."; fi

check() { # check <path> <name to show>: exit 2 with a reason if this tool may not touch the path
  local F="${1//\\//}" SHOWN="$2" P B
  while [[ $F == *//* ]]; do F="${F//\/\///}"; done
  case "$F" in /*|[a-z]:/*) P="$F" ;; *) P="/$F" ;; esac   # so */.git/* also matches a relative .git/config
  B="${F##*/}"

  # Secrets: no file tool reads or writes these.
  case "$B" in
    .env.example|.env.sample|.env.template|.env.*.example|.env.*.sample|.env.*.template) ;;
    .env|.env.*) deny "$SHOWN holds secrets. $ENV_ADVICE" ;;
    *.pem|*.key|*.p12|*.p8|*.pfx|*.keystore|*.jks) deny "$SHOWN is a credential or signing key. Ask the user to handle it." ;;
    id_rsa*.*|id_ed25519*.*|id_ecdsa*.*|id_dsa*.*)   # id_rsa.pub or id_rsa_parser.ts: a public key or source code
      case "$B" in *.bak|*.old|*.orig|*.backup) deny "$SHOWN is a copy of a private SSH key. Ask the user to handle it." ;; esac ;;
    id_rsa*|id_ed25519*|id_ecdsa*|id_dsa*) deny "$SHOWN is a private SSH key. Ask the user to handle it." ;;
    .netrc|.git-credentials) deny "$SHOWN stores login credentials. Ask the user to handle it." ;;
  esac
  case "$P" in
    */.ssh/*.pub|*/.ssh/known_hosts*|*/.ssh/config|*/.ssh/authorized_keys) ;;   # readable; writing is stopped below
    */.ssh/*|*/.secrets/*|*/.gnupg/*|*/.aws/credentials) deny "$SHOWN is inside a protected directory. Ask the user to handle it." ;;
    */claude-code-practices/pushover.env|*/.config/gh/hosts.yml|*/.claude/.credentials.json|*/.codex/auth.json)
      deny "$SHOWN stores credentials. Ask the user to handle it." ;;
  esac
  [ "$TOOL" = Read ] && return 0

  # Everything below is about writing. Reading these files is fine.
  case "$B" in
    *.mobileprovision|id_rsa*|id_ed25519*|id_ecdsa*) deny "$SHOWN is a credential or signing key. Ask the user to handle it." ;;
    package-lock.json|bun.lock|bun.lockb|yarn.lock|pnpm-lock.yaml|Cargo.lock|Package.resolved|poetry.lock|uv.lock|Gemfile.lock|composer.lock|Podfile.lock)
      deny "$SHOWN is generated. Run the package manager instead of editing it by hand." ;;
  esac
  case "$P" in
    */.git/*|*/.git|*/.ssh/*) deny "$SHOWN is inside a protected directory. Use git or ssh commands, or ask the user." ;;
    # A project's own .claude/settings.json is not on this list: only the user-level directory is.
    # The installer's manifest is here because it decides which permission rules uninstall takes out.
    "$CFG"/settings.json|"$CFG"/settings.local.json|"$CFG"/hooks/anthropic-practices/*|"$CFG"/anthropic-practices.manifest.json|\
    "$CFG_REAL"/settings.json|"$CFG_REAL"/settings.local.json|"$CFG_REAL"/hooks/anthropic-practices/*|"$CFG_REAL"/anthropic-practices.manifest.json)
      deny "$SHOWN is one of Claude Code's own control files (user settings, the guard hooks or the installer's manifest). Tell the user what should change and let them make the edit. $OFF" ;;
  esac
  return 0
}

check "$FILE" "$FILE"
[ -n "$REAL" ] && check "$REAL" "$FILE (which resolves to $REAL)"
exit 0
