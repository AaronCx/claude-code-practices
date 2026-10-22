---
name: fix-issue
description: Fix a GitHub issue end to end: read it, reproduce it, fix the root cause, verify, open a PR.
disable-model-invocation: true
---
Analyze and fix GitHub issue $ARGUMENTS.

1. Run `gh issue view $ARGUMENTS` to get the issue details.
2. Understand the problem described in the issue.
3. Search the codebase for the relevant files.
4. If the project has a test suite, write a failing test that reproduces the issue.
5. Implement the fix at the root cause.
6. Run the tests, build, lint, and typecheck the project uses, and fix any failures.
7. Ask the `reviewer` subagent to review the diff against the issue; fix real gaps.
8. Commit with a descriptive message that references the issue.
9. Push and open a PR with `gh pr create`, summarizing the cause, the fix, and the verification you ran.
