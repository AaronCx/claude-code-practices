#!/usr/bin/env python3
"""PreToolUse hook for Bash, user scope.

Blocks the short list of commands that destroy uncommitted work, rewrite shared
history, or put secrets into the transcript. Everything else passes through to the
normal permission flow (exit 0 = no opinion). Exit 2 = blocked; the reason on stderr
is shown to Claude so it can adjust.

Best-effort by design: it looks at the command text, so `bash -c "..."` can slip
past it. Claude Code's permission rules and the auto-mode classifier are the hard
layer; this just removes the common accidents. Set CLAUDE_HOOKS_NO_GUARD=1 to turn
it off for a session.
"""
import json
import os
import re
import sys

if os.environ.get("CLAUDE_HOOKS_NO_GUARD"):
    sys.exit(0)

try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)

cmd = (data.get("tool_input") or {}).get("command") or ""
if not cmd.strip():
    sys.exit(0)

# A command boundary: start of input, or after ; & | ( or a backtick.
START = r"(?:^|[;&|(`]\s*)"

# Paths whose recursive deletion is never what anyone wants from an agent:
# / /* ~ ~/ ~/* $HOME $HOME/ $HOME/* ${HOME} . ./ ./* .. ../ *
BROAD_PATH = (
    r"(?:\"|')?"
    r"(?:/\*?|~(?:/\*?)?|\$HOME(?:/\*?)?|\$\{HOME\}(?:/\*?)?|\.\.?(?:/\*?)?|\*)"
    r"(?:\"|')?"
)

# --force, --force-with-lease, or a short flag group containing f (-f, -uf), as whole words.
FORCE = r"(?:(?<=\s)--force(?:-with-lease)?(?=\s|$)|(?<=\s)-[A-Za-z]*f[A-Za-z]*(?=\s|$))"

FORCE_PUSH = "force-pushing to main/master rewrites shared history. If it is really needed, ask the user to run it."

RULES = [
    (
        START + r"git\s+push\b[^;&|]*" + FORCE + r"[^;&|]*\b(?:main|master)\b",
        FORCE_PUSH,
    ),
    (
        START + r"git\s+push\b[^;&|]*\b(?:main|master)\b[^;&|]*" + FORCE,
        FORCE_PUSH,
    ),
    (
        START + r"git\s+reset\s+--hard\b",
        "git reset --hard discards uncommitted work. Use /rewind, git stash, or ask the user.",
    ),
    (
        START + r"git\s+(?:checkout|restore)\s+(?:--\s+)?\.(?:\s|$)",
        "this discards every uncommitted change in the working tree. Restore specific files, or ask the user.",
    ),
    (
        START + r"git\s+clean\s+-[A-Za-z]*f",
        "git clean -f deletes untracked files. Preview with git clean -n and ask the user.",
    ),
    (
        START + r"git\s+stash\s+(?:drop|clear)\b",
        "dropping stashes loses work. Ask the user.",
    ),
    (
        START
        + r"(?:cat|less|more|head|tail|bat)\s+(?:-\S+(?:\s+\d+)?\s+)*(?:\S*/)?\.env"
        + r"(?:\.(?!example\b|sample\b|template\b)[\w.-]+)?(?:\s|$)",
        "printing a .env file puts secrets into the transcript. Read .env.example, or ask the user which variable matters.",
    ),
    (
        r"\bdrop\s+(?:table|database|schema)\b",
        "dropping tables or databases. Ask the user to do this themselves.",
    ),
]

RM = re.compile(START + r"(?:sudo\s+)?rm\s+((?:-[A-Za-z-]+\s+)+)" + BROAD_PATH + r"(?:\s|$)", re.IGNORECASE)


def deny(why):
    sys.stderr.write(f"Blocked by guard-bash.py: {why}\n")
    sys.exit(2)


for m in RM.finditer(cmd):
    flags = m.group(1).lower()
    if "r" in flags.replace("--", "") or "--recursive" in flags:
        deny("recursive rm of a root, home, or whole-directory path. Target the specific path you mean.")

for pattern, why in RULES:
    if re.search(pattern, cmd, re.IGNORECASE):
        deny(why)

sys.exit(0)
