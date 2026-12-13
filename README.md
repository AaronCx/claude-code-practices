# Anthropic's Claude Code practices, installed globally

One-shot install of the working rules the Claude Code team publishes, applied to every project on this machine through Claude Code's user-level config (`~/.claude/`). Nothing here is invented: each piece maps to a documented Anthropic recommendation, listed below, adapted only where this machine differs (no screen, driven from a phone).

What is and is not public: Anthropic does not publish the internal engineering rulebook for Claude, Claude Code, or the apps. What it does publish is how its own teams use Claude Code, the best-practices guide written by the Claude Code team, and the creator's own setup. That is what this bundle encodes. The published guidance is deliberately small; most of it is about workflow habits, not long rule files, and the docs warn that a bloated CLAUDE.md makes Claude ignore the rules you actually care about.

## Install

On any machine (macOS, Linux, or Windows from Git Bash):

```bash
git clone https://github.com/AaronCx/claude-code-practices.git ~/Developer/claude-code-practices
bash ~/Developer/claude-code-practices/install.sh
```

Other commands, all from the clone:

```bash
bash install.sh --with-verify-gate   # also adds the optional Stop-hook check (see below)
git pull --ff-only && bash install.sh   # update to the latest version; the installer is idempotent
bash test-hooks.sh                   # self-test the hooks on this machine
bash uninstall.sh                    # removes everything it added
```

The installer never edits your existing `~/.claude/CLAUDE.md`; the rules go in `~/.claude/rules/`, which loads with the same priority. Anything it would overwrite is copied to `~/.claude/backups/anthropic-practices-<timestamp>/` first, and only the `hooks` key of `settings.json` is touched. `CLAUDE_CONFIG_DIR` is respected if you set it.

Verify in a fresh session: `/context` (rules file listed under Memory files), `/hooks`, `/agents`, and type `/` to see the four skills. Sessions that were already open pick up the hooks, skills, and agents live; the rules file loads on `/clear` or the next session.

### Platforms

| | Needs | Notes |
| --- | --- | --- |
| macOS | Python 3 (comes with the Xcode command line tools) | Tested here |
| Linux | `python3` from your package manager | Same paths as macOS |
| Windows | Git for Windows, Python 3 | Run the clone and install from Git Bash. Claude Code runs hooks through Git Bash on Windows, so that's the shell they're written for. Any Python works: `python3`, `python`, or the `py` launcher; the hooks find whichever you have and skip the Microsoft Store placeholder |

Line endings are pinned to LF through `.gitattributes`, so a Windows checkout with `core.autocrlf=true` doesn't break the scripts.

## What gets installed

| Installed file | What it does | Anthropic source |
| --- | --- | --- |
| `rules/anthropic-practices.md` → `~/.claude/rules/` | The behavioral rules: verify with a check you ran and show evidence; root cause not symptom; explore, plan, then code for multi-file work; follow existing patterns; stay in scope; fresh-context review before done; what to preserve on compaction | Best practices: "Give Claude a way to verify its work", "Explore first, then plan", "Avoid common failure patterns", compaction instruction example |
| `agents/reviewer.md` → `~/.claude/agents/` | Adversarial reviewer that sees only the diff and the task, flags correctness gaps only, told not to invent findings | Best practices: "Add an adversarial review step", Writer/Reviewer pattern |
| `agents/security-reviewer.md` | Security review subagent, with iOS specifics (Keychain, ATS, entitlements) added | Best practices: "Create custom subagents" example |
| `skills/spec-interview` (`/spec-interview <feature>`) | Interviews you with AskUserQuestion, writes SPEC.md, tells you to implement in a fresh session | Best practices: "Let Claude interview you" |
| `skills/fix-issue` (`/fix-issue <number>`) | gh issue → failing test → fix → checks → review → PR | Best practices: "Create skills" example, plus the verify and review rules |
| `skills/done` (`/done`) | Definition of done: run checks, reviewer subagent, evidence, commit | Composes the verify + review guidance |
| `skills/learn` (`/learn <what went wrong>`) | Turns a correction into one concrete line in the right CLAUDE.md or rules file, under the 200-line target | Memory docs: "When to add to CLAUDE.md"; the Claude Code team's habit of logging every mistake into a shared CLAUDE.md |
| `hooks/protect-files.sh` (PreToolUse Edit\|Write) | Blocks Claude's editor on `.env*`, keys and signing certs (`.pem .key .p8 .p12 .mobileprovision`), lockfiles, `.git/`, `.ssh/`, `.secrets/` | Hooks guide: "Block edits to protected files" |
| `hooks/guard-bash.sh` + `guard-bash.py` (PreToolUse Bash) | Blocks recursive `rm` of `/ ~ . *`, force-push to main/master, `reset --hard`, `checkout .`, `clean -f`, `stash drop`, printing `.env`, `DROP TABLE` | Hooks guide: `block-rm-rf.sh` and `drop table` examples; "hooks for actions that must happen every time with zero exceptions" |
| `hooks/common.sh` | Shared helpers: finds a working Python, extracts fields from the hook's JSON input (with a grep fallback if Python is missing) | |
| `hooks/format-on-edit.sh` (PostToolUse Edit\|Write) | Runs the project's own formatter after each edit: Biome or Prettier (when the project has a config), swiftformat/swift-format, rustfmt, gofmt, ruff/black. No config, no formatter, no action | Hooks guide: "Auto-format code after edits"; Boris Cherny's formatting hook |
| `hooks/reground.sh` (SessionStart, matcher `compact`) | After compaction, injects branch, `git status`, last commits, and a reminder that pre-compaction results are not evidence | Hooks guide: "Re-inject context after compaction" |
| `hooks/notify.sh` (Notification `permission_prompt\|idle_prompt`) | Pushover push when Claude needs an approval from you. Finishing a turn does not push. No-op until configured (below) | Hooks guide: "Get notified when Claude needs input"; Boris Cherny runs parallel sessions with notifications |

### Phone notifications (optional)

The Claude Code team uses desktop notifications so they can run several sessions and switch back when one needs input. On a machine with no screen the equivalent is a push. Create `~/.config/claude-code-practices/pushover.env`:

```
PUSHOVER_TOKEN=your-application-token
PUSHOVER_USER=your-user-key
```

`chmod 600` it. Until that file exists the hook exits silently. If more than one machine pushes to the same phone, add `MACHINE_LABEL="MacBook Air"` (or whatever names this one) to the same file; the push title then starts with it.

### Verify gate (optional, `--with-verify-gate`)

A `Stop` hook of type `agent` that, before Claude is allowed to end a turn, checks whether code changed and re-runs the project's tests/build if so. This is Anthropic's own example of a deterministic "done" gate, but it costs a model call on every turn, so it is off by default. The per-task alternatives the docs recommend: ask for verification in the prompt, set a `/goal` condition, or run `/verify` after Claude's own check passes.

## What is deliberately not here

- Permissions and sandboxing. The docs recommend `/permissions` allowlists and `/sandbox`, but those are personal and per-machine choices. Auto mode (a classifier reviewing actions) is now the default starting mode in Claude Code 2.1.283+.
- Per-project rules. Build commands, conventions, and gotchas belong in each repo's `CLAUDE.md`. Run `/init` in a project to generate one and `/doctor prompt-audit` periodically to prune it.
- Anything Claude Code already ships: `/verify`, `/code-review`, `/goal`, `/batch`, `/loop`, checkpoints and `/rewind`, auto memory. This bundle points at them instead of duplicating them.
- Personal style preferences. Add those as more files in `~/.claude/rules/` if you want them everywhere.

## Honest limits

- Rules files are context, not enforcement. Claude follows them most of the time; hooks are the layer that always runs. That is why the dangerous stuff is in hooks.
- The Bash guard reads the command text. `bash -c "..."` or a script file can route around it. The permission system and the auto-mode classifier are the real backstop; the guard just removes the common accidents.
- If Python disappears from a machine after install, the Bash guard fails open (skips) rather than blocking every command; the file guard keeps working through its grep fallback.
- Hooks run on every matching tool call. All of them are designed to exit 0 fast when there is nothing to do.

## Sources

- Best practices for Claude Code: https://code.claude.com/docs/en/best-practices
- How Claude remembers your project (CLAUDE.md, rules, auto memory): https://code.claude.com/docs/en/memory
- Automate actions with hooks: https://code.claude.com/docs/en/hooks-guide
- How Anthropic teams use Claude Code: https://claude.com/blog/how-anthropic-teams-use-claude-code
- Boris Cherny's publicly shared Claude Code setup (X threads, 2026)
