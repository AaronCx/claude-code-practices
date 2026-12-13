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
bash install.sh --with-verify-gate
bash install.sh --no-permissions
git pull --ff-only && bash install.sh
bash test-hooks.sh
bash test-install.sh
bash uninstall.sh
```

In order: also add the optional Stop-hook check (below); leave out the permission rules (below); update to the latest version; self-test the hooks; self-test the installer (it never touches your real `~/.claude`, and checks that); remove everything the installer added. Flags can go in any order, and unknown flags are refused. Run the scripts from the checkout, not through a symlink.

The installer never edits your existing `~/.claude/CLAUDE.md`; the rules go in `~/.claude/rules/`, which loads with the same priority. Before changing anything it self-checks the two guards in the checkout and stops if one gives a wrong verdict or if `settings.json` is not valid JSON. It copies files first, then merges `settings.json` once, with a backup in `~/.claude/backups/anthropic-practices-<timestamp>/`. It replaces this bundle's own hook entries in place (no duplicates on upgrade), keeps your own hooks and rules, keeps the file's mode and a symlink, and writes nothing when nothing changed. Of `settings.json` it touches only `hooks` and the `deny` and `ask` lists under `permissions`. `CLAUDE_CONFIG_DIR` is respected if you set it.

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
| `hooks/protect-files.sh` (PreToolUse Read\|Edit\|Write\|NotebookEdit) | Read: blocks secrets only (`.env*` except example/sample/template files, key and keystore files, private SSH keys, `.ssh` except public files, `known_hosts`, `config` and `authorized_keys`, `.secrets/`, `.gnupg/`, `.aws/credentials`, `.netrc`, `.git-credentials`, the gh login file, `.claude/.credentials.json`, `.codex/auth.json`, `pushover.env`). Edit and Write: the same, plus `.git/`, lockfiles, signing profiles, and Claude Code's own user-level `settings.json`, `settings.local.json`, this bundle's hooks and the installer's manifest. Letter case and symlinks do not get around it | Hooks guide: "Block edits to protected files" |
| `hooks/guard-bash.sh` + `guard-bash.py` (PreToolUse Bash) | Splits each command the way a shell does and blocks: recursive `rm` of `/`, the home folder, the working folder or a folder above them; force-push or delete of main/master in every documented spelling; `reset --hard`; `checkout`/`restore` of the whole tree; `checkout -f`; `clean -f`; `stash drop`/`clear`; printing `.env` files or `pushover.env`; `DROP TABLE/DATABASE/SCHEMA` when a database client is in the command. It looks through `sudo`, `env`, `command`, `bash -c`, `eval`, `trap`, and `$(...)` even inside double quotes. Guarded words in single quotes and quoted heredocs (how Claude Code writes commit messages) are allowed | Hooks guide: `block-rm-rf.sh` and `drop table` examples; "hooks for actions that must happen every time with zero exceptions" |
| `hooks/common.sh` | Shared helpers: finds a working Python, extracts fields from the hook's JSON input (with a grep fallback if Python is missing) | |
| `hooks/format-on-edit.sh` (PostToolUse Edit\|Write) | Runs the project's own formatter after each edit: Biome or Prettier (when the project has a config), swiftformat/swift-format, rustfmt, gofmt, ruff/black. No config, no formatter, no action | Hooks guide: "Auto-format code after edits"; Boris Cherny's formatting hook |
| `hooks/reground.sh` (SessionStart, matcher `compact`) | After compaction, injects branch, `git status`, last commits, and a reminder that pre-compaction results are not evidence | Hooks guide: "Re-inject context after compaction" |
| `hooks/notify.sh` (Notification `permission_prompt`) | Pushover push when Claude needs an approval from you. Finishing a turn does not push. No-op until configured (below) | Hooks guide: "Get notified when Claude needs input"; Boris Cherny runs parallel sessions with notifications |

### Phone notifications (optional)

The Claude Code team uses desktop notifications so they can run several sessions and switch back when one needs input. On a machine with no screen the equivalent is a push. Create `~/.config/claude-code-practices/pushover.env`:

```
PUSHOVER_TOKEN=your-application-token
PUSHOVER_USER=your-user-key
```

`chmod 600` it. Until that file exists the hook exits silently. If more than one machine pushes to the same phone, add `MACHINE_LABEL="MacBook Air"` (or whatever names this one) to the same file; the push title then starts with it.

### Permission rules (on by default; `--no-permissions` leaves them out)

Deny and ask rules hold in every permission mode, including `--dangerously-skip-permissions`, so they are the layer that still works when you run in bypass mode. `settings.permissions.json` adds:

- **Deny:** reading `.env` files and credential stores (`~/.ssh`, `~/.aws`, `~/.gnupg`, gcloud, Azure, `.netrc`, `.git-credentials`, the gh login file, this bundle's Pushover file, Claude Code's own credentials file); editing Claude Code's user-level settings, every hook script under `~/.claude/hooks` (yours too) and this bundle's manifest; `gh auth token` and `gh auth status --show-token`.
- **Ask:** `git push` (also as `git -C <dir> push`), `sudo`, `gh` commands that change a repository, release, secret, workflow, gist, SSH key or login, `gh api` calls that write, and the Gmail and Drive connector tools that send, forward, share or trash.

Rules you add yourself stay where they are. What the bundle added is recorded in `anthropic-practices.manifest.json` next to `settings.json`: a later install removes rules the repo has dropped, and uninstall removes exactly those. Machine-specific rules that do not belong in a public repo go in `~/.config/claude-code-practices/permissions.local.json`, in the same shape (deny and ask only); the installer adds them after the repo's rules.

What they cost: `Read(~/.ssh/**)` also hides `~/.ssh/config`, `known_hosts` and public keys from Claude's file tools, and `gh api graphql -f query=...` asks every time. The rules match command text, so `bash -c "git push"` or a script that pushes is not caught; the Bash guard and your own review are the other layers.

Versions: block-on-failure for the guards needs Claude Code 2.1.295 or later (with an older or unreadable version the installer leaves it out and says so). Before 2.1.341 the installer still adds the rules but prints a warning: on those versions Grep can freeze while Read deny rules are set (press Esc; re-run with `--no-permissions` if it keeps happening), and a running session can undo the installer's edit, so check `/permissions` in a new session afterwards.

### Verify gate (optional, `--with-verify-gate`)

A `Stop` hook of type `agent` that, before Claude is allowed to end a turn, checks whether code changed and re-runs the project's tests/build if so. This is Anthropic's own example of a deterministic "done" gate, but it costs a model call on every turn, so it is off by default. The per-task alternatives the docs recommend: ask for verification in the prompt, set a `/goal` condition, or run `/verify` after Claude's own check passes.

## What is deliberately not here

- Allow rules and sandboxing. The docs recommend `/permissions` allowlists and `/sandbox`, but those are personal and per-machine choices. Auto mode (a classifier reviewing actions) is now the default starting mode in Claude Code 2.1.283+.
- Per-project rules. Build commands, conventions, and gotchas belong in each repo's `CLAUDE.md`. Run `/init` in a project to generate one and `/doctor prompt-audit` periodically to prune it.
- Anything Claude Code already ships: `/verify`, `/code-review`, `/goal`, `/batch`, `/loop`, checkpoints and `/rewind`, auto memory. This bundle points at them instead of duplicating them.
- Personal style preferences. Add those as more files in `~/.claude/rules/` if you want them everywhere.

## Honest limits

- Rules files are context, not enforcement. Claude follows them most of the time; hooks are the layer that always runs. That is why the dangerous stuff is in hooks.
- The guards, the deny rules and the ask rules are a safety net for a cooperative model's accidents, not a security boundary against a model steered by hostile text. In bypass mode nothing else reviews Claude's actions, so keep what an agent could steal small: few credentials on the machine, narrow tokens, passphrases on keys, a spend limit, backups.
- What the Bash guard does not catch: script files (`bash x.sh`, `make`, `npm run`), interpreter one-liners (`python -c`, `node -e`), text piped into a shell, `xargs` and `find -exec`, `ssh host '...'`, `docker run`, aliases and functions, a variable used as the command name, brace expansion, `.env` readers other than `cat less more head tail bat`, SQL other than `DROP`, and Bash writing to files the file guard protects. The file guard does not see Grep, Glob or MCP tools; the deny rules cover Grep and Glob on a best-effort basis.
- Some forms are blocked on purpose even though they are often fine: a force push that names no branch (name it: `git push --force-with-lease origin <branch>`), a force push whose branch is a variable, and `cat` of `.env.test` or `.env.schema`.
- Both guards block when they cannot run (no Python, a half-copied file, a crash). Start Claude Code with `CLAUDE_HOOKS_NO_GUARD=1` (Bash guard) or `CLAUDE_HOOKS_NO_PROTECT=1` (file guard) to switch one off. If a registered script is missing or cannot start, those variables do nothing, because the script that reads them never runs: re-run `install.sh` (or `uninstall.sh`) from a terminal. Claude cannot repair it from inside the session.
- Hooks run on every matching tool call. All of them are designed to exit 0 fast when there is nothing to do.

## Sources

- Best practices for Claude Code: https://code.claude.com/docs/en/best-practices
- How Claude remembers your project (CLAUDE.md, rules, auto memory): https://code.claude.com/docs/en/memory
- Automate actions with hooks: https://code.claude.com/docs/en/hooks-guide
- How Anthropic teams use Claude Code: https://claude.com/blog/how-anthropic-teams-use-claude-code
- Boris Cherny's publicly shared Claude Code setup (X threads, 2026)
