#!/bin/bash
# SessionStart hook (matcher: compact), user scope.
# After context compaction, re-ground Claude in the real state of the working tree.
# Whatever this prints to stdout is added to Claude's context.

cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || exit 0
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0

echo "Context was just compacted. Working tree right now:"
echo "branch: $(git branch --show-current 2>/dev/null)"
STATUS=$(git status --short 2>/dev/null | head -40)
if [ -n "$STATUS" ]; then echo "$STATUS"; else echo "(clean)"; fi
echo "recent commits:"
git log --oneline -5 2>/dev/null
echo "Results from before compaction do not count as evidence; re-run any check before claiming it passes."
exit 0
