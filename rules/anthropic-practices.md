# Working rules

Source: Anthropic's published Claude Code best practices (code.claude.com/docs/en/best-practices). User-level rule, loaded in every project.

## Verify before you say done
- "Done" means a check you ran passed after your last edit: tests, a build, a typecheck, a linter, or a screenshot compared to the design. Use whatever the project has. If it has nothing, write the smallest test that proves the change.
- Show the evidence: the command you ran and what it returned. Never report a result you did not observe in this session.
- Fix root causes. Never make a check pass by deleting or skipping tests, loosening types, swallowing errors, or adding ignore comments.

## Explore, then plan, then code
- For a change that touches several files, unfamiliar code, or an unclear approach: read the relevant code first, then state a short plan (files, approach, how you will verify) before editing.
- If the diff fits in one sentence, skip the plan and make the change.
- Follow the patterns already in the codebase before introducing new ones, and name the file you modeled the change on.
- Use subagents for broad investigation so the main context stays on the task.

## Stay in scope
- Change only what the task needs. No drive-by refactors, renames, or dependency bumps. Mention what else you noticed instead of fixing it.
- No abstractions, options, or defensive code for cases that cannot happen.

## Before finishing a non-trivial change
- Have the `reviewer` subagent check the diff against the task in a fresh context. Fix gaps that affect correctness or the stated requirements; treat style notes as optional.

## Context
- When compacting, always preserve: the list of modified files, the commands that verify the work, and any open decisions.
- If you have been corrected twice on the same thing in one session, say so and suggest `/clear` with a better prompt instead of trying a third variation.
