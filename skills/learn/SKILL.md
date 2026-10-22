---
name: learn
description: Turn a mistake or a correction into one durable rule in the right CLAUDE.md or rules file, without bloating it.
disable-model-invocation: true
---
Something went wrong or the user corrected you: $ARGUMENTS

1. Write the lesson as one concrete, verifiable line. "Run `bun test` before committing", not "test more carefully".
2. Pick the file: this project's CLAUDE.md (or `.claude/rules/<topic>.md` if it only applies to part of the codebase) when the lesson is about this codebase; `~/.claude/rules/` when it applies to every project.
3. Read that file first. If a line already covers this, sharpen it instead of adding a duplicate. Keep the file under 200 lines; if adding would push it over, propose what to cut.
4. Skip anything Claude could derive from the code itself.
5. Show the exact edit and wait for approval before writing it.
