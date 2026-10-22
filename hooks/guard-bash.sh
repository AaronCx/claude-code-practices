#!/bin/bash
# PreToolUse hook (matcher: Bash), user scope. Runs guard-bash.py with whichever Python this
# machine has (python3, python, or the Windows py launcher). If none is found the guard is
# skipped, since a broken hook would stall every command; install.sh checks for Python so
# this should not happen on a normal install.
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
PY=$(find_py) || exit 0
exec $PY "$(dirname "${BASH_SOURCE[0]}")/guard-bash.py"
