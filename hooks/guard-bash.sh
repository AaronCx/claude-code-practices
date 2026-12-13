#!/bin/bash
# PreToolUse hook (matcher: Bash), user scope. Runs guard-bash.py with whichever Python this
# machine has (python3, python, or the Windows py launcher).
# The guard fails closed: with no working Python, or with part of the install missing, there is
# no verdict, so the command is blocked. CLAUDE_HOOKS_NO_GUARD=1 is therefore read here, before
# Python is looked for, or a machine that lost its Python could not be unblocked. install.sh
# checks for Python, so none of this should happen on a normal install.
[ -n "${CLAUDE_HOOKS_NO_GUARD:-}" ] && exit 0
DIR="$(dirname "${BASH_SOURCE[0]}")"
deny() { echo "Blocked by guard-bash.py: $1 Start Claude Code with CLAUDE_HOOKS_NO_GUARD=1 to switch the guard off." >&2; exit 2; }
for f in common.sh guard-bash.py; do
  [ -f "$DIR/$f" ] || deny "$DIR/$f is missing, so the command could not be checked. Run install.sh again."
done
. "$DIR/common.sh"
PY=$(find_py) || deny "no working Python (python3, python or py) was found, so the command could not be checked. Install Python 3."
# Not exec: a guard-bash.py that cannot run at all (a half-written copy, a Python that crashes on
# start) exits 1 or worse with no reason Claude can act on. Only 0 and 2 are verdicts; anything
# else gets a reason of its own, instead of the traceback.
err=$($PY "$DIR/guard-bash.py" 2>&1); rc=$?
case $rc in 0|2) [ -z "$err" ] || printf '%s\n' "$err" >&2; exit $rc ;; esac
deny "guard-bash.py could not run (exit $rc), so the command could not be checked. Run install.sh again."
