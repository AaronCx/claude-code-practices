#!/bin/bash
# Pipes sample tool calls through the hooks and checks the verdicts.
# Exit 2 means blocked, exit 0 means allowed. Run from anywhere: bash test-hooks.sh
# Every command and path below is data on a hook's standard input; none of it is run. Fixture
# files are made at run time in a mktemp folder, which also stands in for the home directory.
set -u
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SRC/hooks/common.sh"
PY=$(find_py) || { echo "python not found; cannot run tests"; exit 1; }
pass=0; fail=0
# A shell that has the overrides set must still test the hooks.
unset CLAUDE_HOOKS_NO_GUARD CLAUDE_HOOKS_NO_PROTECT CLAUDE_HOOKS_NO_FORMAT CLAUDE_CONFIG_DIR
T=$(mktemp -d)
# The same folder as a tool payload names it: a Windows path under Git Bash, no different elsewhere.
W=$(cd "$T" && pwd -W 2>/dev/null) || W=$T
FAKE="$W/home"   # HOME for the two guards
FX="$W/fx"       # files with protected names, and links to them

guard()   { HOME="$FAKE" bash "$SRC/hooks/guard-bash.sh"; }
protect() { HOME="$FAKE" bash "$SRC/hooks/protect-files.sh"; }
format()  { bash "$SRC/hooks/format-on-edit.sh"; }
reground(){ bash "$SRC/hooks/reground.sh"; }
# The same two guards on a machine with no working Python: the stand-ins fail the way the
# Microsoft Store stub does, so find_py comes back empty.
mkdir -p "$T/nopy"
for c in python3 python py; do printf '#!/bin/bash\nexit 9\n' > "$T/nopy/$c"; chmod +x "$T/nopy/$c"; done
guard_nopy()   { PATH="$T/nopy:$PATH" guard; }
protect_nopy() { PATH="$T/nopy:$PATH" protect; }

check() { # check <expected-exit> <hook> <json>
  local want="$1" hook="$2" json="$3" got
  printf '%s' "$json" | "$hook" >/dev/null 2>&1; got=$?
  if [ "$got" = "$want" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $hook: expected exit $want, got $got for $json"; fi
}
check_msg() { # check_msg <hook> <json> <text>: blocked, and the reason shown to Claude contains <text>
  local hook="$1" json="$2" text="$3" err got
  err=$(printf '%s' "$json" | "$hook" 2>&1 >/dev/null); got=$?
  case "$got:$err" in
    "2:Blocked by "*"$text"*) pass=$((pass+1)) ;;
    *) fail=$((fail+1)); echo "FAIL $hook: expected a block that says '$text', got exit $got '$err' for $json" ;;
  esac
}
timed() { # timed <expected-exit> <label> <command>: the guard's verdict, reached within 3 seconds
  local want="$1" label="$2" json got start
  json=$(bash_json "$3"); start=$SECONDS
  printf '%s' "$json" | guard >/dev/null 2>&1; got=$?
  if [ "$got" = "$want" ] && [ $((SECONDS - start)) -le 3 ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL guard ($label): expected exit $want within 3s, got $got after $((SECONDS - start))s"; fi
}
# bash_json <command> [cwd]; the file-tool helpers take <path> [cwd]
bash_json() { printf '{"tool_name":"Bash","cwd":"%s","tool_input":{"command":%s}}' "${2:-/tmp}" "$(printf '%s' "$1" | $PY -c 'import json,sys; print(json.dumps(sys.stdin.read()))')"; }
edit_json() { printf '{"tool_name":"Edit","cwd":"%s","tool_input":{"file_path":"%s","old_string":"x","new_string":"see \\"file_path\\": \\"/p/.env\\" in docs"}}' "${2:-/tmp}" "$1"; }
write_json(){ printf '{"tool_name":"Write","cwd":"%s","tool_input":{"file_path":"%s","content":"x"}}' "${2:-/tmp}" "$1"; }
read_json() { printf '{"tool_name":"Read","cwd":"%s","tool_input":{"file_path":"%s"}}' "${2:-/tmp}" "$1"; }
nb_json()   { printf '{"tool_name":"NotebookEdit","cwd":"%s","tool_input":{"notebook_path":"%s","new_source":"x"}}' "${2:-/tmp}" "$1"; }

# ---------------------------------------------------------------------------------------------
# guard-bash
# ---------------------------------------------------------------------------------------------

# guard-bash: blocked
for c in 'rm -rf /' 'rm -rf ~' 'sudo rm -rf /' 'rm -fr .' 'rm -r -f /' 'rm -rf ./' 'rm -rf "$HOME"' 'cd /tmp && rm -rf *' \
         'git push --force origin main' 'git push origin main -f' 'git push -f origin HEAD:master' 'git push --force-with-lease origin main' \
         'git reset --hard HEAD~1' 'git checkout -- .' 'git checkout .' 'git restore .' 'git clean -fd' 'git stash drop' \
         'cat .env' 'cat ./config/.env.local' 'head -n 5 .env' 'export $(cat .env | xargs)' 'psql -c "DROP TABLE users"'; do
  check 2 guard "$(bash_json "$c")"
done
# guard-bash: allowed
for c in 'rm -rf node_modules' 'rm -rf ./build/' 'rm -f /tmp/x.log' 'rm -rf /tmp/build' 'git push origin feature/x' \
         'git push --force-with-lease origin feature/x' 'git push origin main --follow-tags' 'git reset --soft HEAD~1' 'git checkout main' \
         'git restore --staged .' 'git restore src/app.ts' 'git clean -n' 'git stash list' 'cat .env.example' 'cat .envrc' \
         'grep -r "rm -rf /" docs/' 'echo "git reset --hard" >> notes.md' 'bun test' 'ls -la'; do
  check 0 guard "$(bash_json "$c")"
done

# guard-bash: blocked wherever the command sits. After a newline or a line continuation, after
# blanks, VAR=value words, env, command, sudo, a keyword or a bracket, with an absolute path to the
# binary, with git's own options before the subcommand, and with the flag in another position.
for c in $'cd /tmp\nrm -rf *' $'git fetch\ngit reset --hard origin/main' $'ls\ncat .env' $'git add -A\ngit push --force origin main' \
         ' rm -rf ~' $'\tgit reset --hard' $'git reset \\\n  --hard' $'git re\\\nset --hard' $'rm -rf \\\n  ~' \
         'FOO=1 rm -rf ~' 'GIT_TRACE=1 git reset --hard' 'FOO="a b" git clean -fd' 'env X=1 git reset --hard' 'env -i PATH=/usr/bin git stash drop' \
         'env npm_config-x.y=1 git reset --hard' \
         'command git reset --hard' 'command rm -rf ~' '/bin/rm -rf ~' '/usr/bin/git reset --hard' '\rm -rf ~' 'sudo -n rm -rf /' \
         'time rm -rf ~' 'nohup rm -rf ~ &' 'timeout 30 git clean -fdx' 'caffeinate -i git reset --hard' 'stdbuf -o0 git stash drop' \
         'sudo -iu root rm -rf /' 'sudo -uroot rm -rf /' 'sudo --user root rm -rf /' 'timeout --signal KILL 5 rm -rf ~' \
         'function f { git reset --hard; }; f' '$SUDO rm -rf /' '${DRY_RUN:+echo} git reset --hard' \
         'git -C /repo reset --hard' 'git -c core.editor=true reset --hard' 'git --no-pager reset --hard' 'git -C repo push --force origin main' \
         'git -C repo checkout .' 'git -C repo clean -fdx' 'git -C repo stash drop' 'git reset HEAD~1 --hard' 'git reset -q --hard' \
         'git clean --force -d' 'git clean -d -f' 'git checkout HEAD -- .' 'git checkout main -- .' 'git restore --worktree .' 'git restore --staged --worktree .' \
         'if true; then rm -rf ~ ; fi' 'for d in a; do rm -rf ~ ; done' '{ git reset --hard; }' '! rm -rf ~' 'rm -rf ~; echo done' 'rm -rf /;ls' \
         'rm -rf ~&&echo ok' '(rm -rf .)' '(cd build && rm -rf *)' 'git checkout .; echo done' 'git restore .&& echo ok' 'cat .env|grep KEY' '(cat .env)' \
         'git stash && git stash drop' 'git stash clear'; do
  check 2 guard "$(bash_json "$c")"
done
# guard-bash: the other spellings of "throw away every uncommitted change" are blocked too; making a
# branch or switching to one is not.
for c in 'git checkout -f' 'git checkout --force HEAD' 'git switch --discard-changes main' 'git switch -f main' "git restore ':(top)'" \
         'git restore ./.' 'git checkout -- "$PWD"' "git checkout -- '**'" 'git checkout -- src/..'; do
  check 2 guard "$(bash_json "$c")"
done
for c in 'git checkout -b feature/force-push-docs' 'git switch -c fix/f' 'git switch main' 'git checkout -q main'; do
  check 0 guard "$(bash_json "$c")"
done

# guard-bash: blocked inside bash -c, sh -c, zsh -c and eval strings, in a script handed to a shell on
# its standard input, and inside $(...) or backticks, which run even between double quotes.
for c in "bash -c 'git reset --hard'" 'bash -c "rm -rf ~"' 'sh -c "git clean -fd"' "zsh -c 'git checkout .'" "bash -lc 'git stash clear'" \
         "sudo bash -c 'rm -rf /'" 'eval "git reset --hard"' 'eval git push -f origin main' "bash -c 'sh -c \"cat .env\"'" \
         "bash -c -- 'git reset --hard'" "bash -o pipefail -c 'git clean -fd'" "dash -c 'git reset --hard'" \
         $'bash <<\'EOF\'\ngit reset --hard\nEOF' 'sh <<< "git clean -fd"' \
         'echo "$(git reset --hard)"' 'x="$(cat .env)"' 'echo "`git clean -fd`"' 'echo "stash: $(git stash drop)"' 'diff <(cat .env) .env.example'; do
  check 2 guard "$(bash_json "$c")"
done
# The shell runs backticks inside double quotes, so this commit message would run the command it
# quotes. It must stay blocked: single quotes or a quoted heredoc (below) are the safe spellings.
check 2 guard "$(bash_json 'git commit -m "docs: `git reset --hard` is blocked"')"

# guard-bash: allowed, guarded text the shell would not run. Single quotes, comments, and a heredoc
# with a quoted delimiter, which is the shape Claude Code itself uses for commit messages and
# pull request bodies.
commit=$'git commit -m "$(cat <<\'EOF\'\ndocs: explain why `git reset --hard` is blocked\n\nIt\'s stricter now (git clean -fd too).\n\nCo-Authored-By: X <x@example.invalid>\nEOF\n)"'
pr=$'gh pr create --title "guard fixes" --body "$(cat <<\'EOF\'\n## Summary\n- block `git clean -fd`\n- don\'t block `rm -rf /` in prose; DROP TABLE is only a word here\nEOF\n)"'
notes=$'cat > NOTES.md <<\'EOF\'\n- `git reset --hard` discards work\n- `git checkout .` too\nEOF'
script=$'python3 - <<\'PY\'\nimport os\nprint(os.getcwd())  # don\'t touch\nPY\ngit status'
plain=$'cat > NOTES.md <<EOF\ngit reset --hard and rm -rf / are only words here, it\'s fine\nEOF\ngit status'
tight=$'git commit -m "$(cat <<\'EOF\'\nuse `git stash`, never `git reset --hard`\nEOF)"'
for c in "$commit" "$pr" "$notes" "$script" "$plain" "$tight" \
         "git commit -m 'docs: note that \`git reset --hard\` is blocked by the guard'" "gh pr create --title x --body 'Do not run \`git clean -fd\` here'" \
         "echo 'a; rm -rf /'" "grep -rnE 'a|git reset --hard' docs/" 'git commit -m "note (git reset --hard is blocked)"' \
         'ls # note; git reset --hard' $'# git reset --hard would lose work\ngit status' 'echo done # all good' \
         "npm test -- --grep 'it\\'s ok'" $'echo "it\'s fine" && git status' 'git checkout -b fix/reset-hard-docs' 'git -C /repo status' \
         'git clean -nfd' 'git clean -fdn' 'git restore . --staged' "git diff HEAD~1 -- . ':!package-lock.json'" 'git checkout main -- src/app.ts' \
         'docker run --rm -v "$PWD":/app -w /app node:22 npm test' 'cat .env.local.example' 'cat .env.example.local' 'cat docs/pushover.env.md' \
         'set -a; source .env; set +a; npm run dev' '. ./.env && npm start'; do
  check 0 guard "$(bash_json "$c")"
done
# guard-bash: blocked, shapes where a careless reading loses track of what runs. A # inside a word is
# not a comment; apostrophes in comments are not quotes; a heredoc marker inside a string opens
# nothing; an unquoted heredoc still runs its backticks; what follows a heredoc is a command again;
# a comment cannot be continued with a backslash; \' ends nothing inside $'...'; << in arithmetic;
# (# in an argument is a zsh glob flag, not a comment.
for c in 'echo a#b; git reset --hard' $'# don\'t lose work\ngit reset --hard\n# it\'s done' $'echo "<<\'X\'"\ngit reset --hard' \
         'ls *(#qN); git reset --hard' 'ls (#i)readme*; git reset --hard' \
         $'cat > NOTES.md <<EOF\nlast run: `git reset --hard`\nEOF' $'cat <<\'EOF\'\nsome text\nEOF\ngit reset --hard' \
         $'x=$(\n  # don\'t ask (why\n  echo hi\n)\ngit clean -fd\necho "it\'s done"' $'# docker run \\\ngit reset --hard' \
         $'echo $\'it\\\'s\'; git reset --hard; echo \'x\'' $'x=$((1 << 4))\ngit reset --hard' $'cat <<-\'EOF\'\n\ttext\n\tEOF\ngit stash drop'; do
  check 2 guard "$(bash_json "$c")"
done
# guard-bash: more ways to run a command. zsh's precommand modifiers and =cmd (the session shell on a
# Mac is zsh), trap strings (run later, like eval), csh, tcsh and su -c, escapes inside $'...', a digit
# in a flag group (-4f is -4 -f), and git options that take their value in the next word.
for c in 'noglob rm -rf ~' 'nocorrect git reset --hard' '=rm -rf ~' '- git reset --hard' "trap 'rm -rf ~' EXIT; true" 'trap -- "git reset --hard" EXIT' \
         "csh -c 'rm -rf ~'" "tcsh -c 'git reset --hard'" "su root -c 'rm -rf /'" \
         "rm -rf \$'\\x2f'" "rm -rf \$'\\176'" "git reset \$'\\x2d-hard'" "cat \$'.\\x65nv'" "git \$'\\u0072eset' --hard" \
         'git push -4f origin main' 'git push -6f origin main' 'git --config-env core.x=HOME reset --hard' 'git --attr-source HEAD reset --hard'; do
  check 2 guard "$(bash_json "$c")"
done
for c in "trap 'rm -rf \"\$tmp\"' EXIT" 'trap - EXIT' 'trap -p' "echo \$'a\\tb\\n'" "printf \$'\\x41\\n'" 'git push -4 origin feature/x'; do
  check 0 guard "$(bash_json "$c")"
done

# guard-bash: force pushes to main or master in the spellings git documents (a + refspec, a delete,
# a lease that names the branch, a destination after the colon). Other branches stay allowed, and a
# flag on the next line belongs to the next command.
for c in 'git push origin +main' 'git push origin +HEAD:refs/heads/master' 'git push origin :main' 'git push --delete origin main' 'git push origin -d master' \
         'git push --force-with-lease=main origin main' 'git push --force-with-lease=main origin' 'git push -f origin HEAD:main' 'git push -fu origin main' \
         'git push --force-with-lease origin HEAD:refs/heads/main' 'git -C /repo push origin +refs/heads/master' 'git push --force --all origin' 'git push --mirror origin' \
         'git push --force origin MAIN' "git push --force origin 'refs/heads/*:refs/heads/*'" 'git push -f origin heads/main'; do
  check 2 guard "$(bash_json "$c")"
done
for c in 'git push --force-with-lease origin fix/main-menu' 'git push -f origin feature/master-detail' 'git push --force origin my-main-branch' \
         'git push origin +feature/x' 'git push origin --delete feature/x' 'git push origin :old-branch' 'git push origin feature/x --force-with-lease' \
         'git push --force-with-lease=feature/x origin feature/x' 'git push -o ci.skip -f origin feature/x' 'git push origin HEAD:main' \
         "git push -f origin 'refs/tags/*'" \
         $'git push origin main\nrm -f /tmp/build.lock' $'git push -u origin feature/x\ngh pr create --base main -f'; do
  check 0 guard "$(bash_json "$c")"
done
# A force push that names no branch (or names it with a variable the guard cannot read) pushes the
# branch that is checked out: blocked on main, blocked when the branch cannot be worked out (here,
# not a repository), allowed on a feature branch. The directory is the one given with git -C, else
# the session's cwd.
mkdir -p "$W/work/sub"
git init -q "$W/on-main" >/dev/null 2>&1 && git -C "$W/on-main" symbolic-ref HEAD refs/heads/main
git init -q "$W/on-feature" >/dev/null 2>&1 && git -C "$W/on-feature" symbolic-ref HEAD refs/heads/feature/x
for c in 'git push -f' 'git push --force origin' 'git push --force-with-lease' 'git push -f origin HEAD' 'git push origin +HEAD'; do
  check 2 guard "$(bash_json "$c" "$W/on-main")"
  check 2 guard "$(bash_json "$c" "$W/work")"
  check 0 guard "$(bash_json "$c" "$W/on-feature")"
done
# A branch given as a variable or a substitution cannot be read here at all, so that is blocked on any branch.
for c in 'git push --force origin "$(git branch --show-current)"' 'git push -f origin "$BRANCH"' 'B=main; git push -f origin "$B"'; do
  check 2 guard "$(bash_json "$c" "$W/on-feature")"
done
check 2 guard "$(bash_json "git -C $W/on-main push -f" "$W/on-feature")"
check 0 guard "$(bash_json "git -C $W/on-feature push -f" "$W/on-main")"
check 0 guard "$(bash_json 'git -C on-feature push --force' "$W")"
# ...and a directory with a space in its name is found either way.
git init -q "$W/my repo" >/dev/null 2>&1 && git -C "$W/my repo" symbolic-ref HEAD refs/heads/feature/x
check 0 guard "$(bash_json 'git push -f' "$W/my repo")"
check 0 guard "$(bash_json "git -C '$W/my repo' push -f" "$W/on-main")"
check 2 guard "$(bash_json "rm -rf '$W/my repo'" "$W/my repo/src")"
check_msg guard "$(bash_json 'git push -f' "$W/on-main")" 'Name the remote and the branch'
# The branch is read when the hook runs, which is before the command does. After a checkout, a
# switch or a cd earlier in the same command it is no longer known, so the push has to name it.
for c in 'git checkout main && git push -f' 'git switch main; git push --force-with-lease' 'cd ../on-main && git push -f' \
         'git branch -M main && git push -f origin HEAD'; do
  check 2 guard "$(bash_json "$c" "$W/on-feature")"
done
check 0 guard "$(bash_json 'git checkout feature/x && git push -f origin feature/x' "$W/on-feature")"
# --git-dir, --work-tree or GIT_DIR point git at another repository, whose branch the guard does not look up.
for c in 'git --git-dir=../on-main/.git push -f' 'git --git-dir ../on-main/.git push -f' 'GIT_DIR=../on-main/.git git push -f' \
         'git --work-tree=../on-main --git-dir=../on-main/.git push -f' 'export GIT_DIR=../on-main/.git; git push -f'; do
  check 2 guard "$(bash_json "$c" "$W/on-feature")"
done
check 0 guard "$(bash_json 'git --git-dir=../on-main/.git push -f origin feature/x' "$W/on-feature")"

# guard-bash: recursive rm of the working directory, the home directory, or a directory above one
# of them, however the path is written. A sibling or something inside them is fine, and so is rm
# without a recursive flag.
for c in 'rm -rf ../..' 'rm -rf "$PWD"' 'rm -rf $PWD/' 'rm -rf "$(pwd)"' 'rm -rf "$HOME"/' 'rm -rf "$HOME"/*' 'rm -rf "${HOME}"/*' 'rm -rf "${HOME:?}/"*' \
         'rm -rf ${HOME}' 'rm -rf build ~' 'rm -rf -- ~' 'rm -rf ~/' 'rm -rf .*' 'rm -r --force ..' 'rm --recursive --force ./' 'rm -Rf ~' \
         "rm -rf $FAKE" "rm -rf $W/work" "rm -rf $W" "rm -rf $(printf '%s' "$FAKE" | tr '[:lower:]' '[:upper:]')" 'rm -rf **' \
         'cd .. && rm -rf sub' 'cd ../.. && rm -rf work' "cd $W && rm -rf work/sub/" \
         'rm -rf "${PWD:?}"' 'rm -rf "${PWD:?}"/*' 'rm -rf "$(pwd -P)"' 'rm -rf ~+' 'rm -rf ~+/*' 'cd -P .. && rm -rf sub' 'cd -- .. && rm -rf sub'; do
  check 2 guard "$(bash_json "$c" "$W/work/sub")"
done
for c in 'rm -rf ../build' 'rm -rf "$HOME/.cache/thing" ~/Library/Caches/foo' 'rm -rf node_modules dist .next' 'rm --verbose *' 'rm --force *' \
         'rm -rf build 2>/dev/null; mkdir -p build' "rm -rf $W/work/sub/out" "find . -name '*.orig' -exec rm -rf {} +" \
         'cd /tmp && rm -rf build' 'cd .. && rm -rf other' 'cd build && rm -rf out' 'cd "$SOMEWHERE" && rm -rf sub' \
         'cd "$SOMEWHERE" && rm -rf ../../sub'; do
  check 0 guard "$(bash_json "$c" "$W/work/sub")"
done

# guard-bash: printing a .env file however the name is written (a glob or a brace list that reaches
# one counts), and the repo's own secrets file. Globs that cannot reach one are fine.
for c in 'cat ".env"' 'cat < .env' 'cat README.md .env' 'cat .ENV' 'cat .env*' 'cat .env.p*' 'cat .env?' 'cat .env{,.local}' 'cat .e*' 'tail -n +1 .env.production' \
         'cat ~/.config/claude-code-practices/pushover.env' 'head -3 "$HOME/.config/claude-code-practices/pushover.env"' 'less /Users/a/claude-code-practices/pushover.env' \
         'cd ~/.config/claude-code-practices && cat pushover.env' 'cat ~/.config/claude-code-practices/*.env' 'cat ~/.config/claude-code-practices/push*' \
         'cat ~/.config/claude-code-practices//pushover.env' 'cat ~/.config/claude-code-practices/./pushover.env' 'head ~/.config/claude-code-practices/pushover.en?' \
         'cd ~/.config/claude-code-practices && cat *.env' 'cat ~/.config/Claude-Code-Practices/{a,pushover}.env'; do
  check 2 guard "$(bash_json "$c")"
done
for c in 'cat *.md' 'head -5 *' 'cat .envrc*' 'cat .env.example*' 'cat .eslintrc*' 'cat config/*.json' 'cat .env.development.sample' 'cat .env.staging.template' \
         'cat ~/.config/claude-code-practices/permissions.local.json' 'cat ~/.config/claude-code-practices/*.json'; do
  check 0 guard "$(bash_json "$c")"
done

# guard-bash: the SQL rule needs a database client somewhere in the command, also at the far end of
# a pipe or wrapped by docker or kubectl. A search or a commit message with the same words is fine.
for c in "echo 'DROP TABLE users' | psql mydb" 'docker compose exec db psql -c "DROP TABLE users"' 'kubectl exec -it pg-0 -- psql -c "drop database app"' \
         $'sqlite3 app.db <<\'SQL\'\nDROP TABLE users;\nSQL' 'mysql -e "drop schema app"' 'sudo -u postgres psql -c "DROP DATABASE app"' \
         '/usr/local/bin/psql -c "DROP TABLE users"'; do
  check 2 guard "$(bash_json "$c")"
done
for c in 'grep -ri "drop table" migrations/' "rg -i 'DROP TABLE' -l" 'git commit -m "feat: drag and drop table rows"' "git log --grep='drop table'" 'psql -c "SELECT 1"' \
         'grep -r "drop table" docs/mysql'; do
  check 0 guard "$(bash_json "$c")"
done

# guard-bash fails closed. No command to judge is not an error; input it cannot read is, and so is
# a bug in the guard itself (here, nesting deeper than it can follow). The reason names the way out.
check 0 guard '{"tool_name":"Bash","tool_input":{}}'
check 0 guard '{"tool_name":"Bash","cwd":"/tmp","tool_input":{"command":""}}'
check 0 guard '{"tool_name":"Bash","tool_input":{"command":null}}'
for j in 'not json' '' '{"tool_name":"Bash","tool_input":{"command":"ls"' '{"tool_input":{"command":"ls"}} trailing' '[]' '{"tool_input":"ls"}' '{"tool_input":{"command":["ls"]}}'; do
  check 2 guard "$j"
done
check_msg guard 'not json' 'guard-bash.py: the hook input could not be read'
check_msg guard 'not json' 'CLAUDE_HOOKS_NO_GUARD=1'
check_msg guard "$(bash_json "$(printf '$(%.0s' $(seq 1 3000))")" 'CLAUDE_HOOKS_NO_GUARD=1'
# Three layers of eval or bash -c are followed; more than that is refused instead of followed forever.
check_msg guard "$(bash_json 'eval eval eval git reset --hard')" 'git reset --hard discards'
check_msg guard "$(bash_json 'eval eval eval eval eval ls')" 'too many layers'
# The override is read by the shell wrapper before it looks for Python, so it still works on a
# machine where Python has gone missing; without it, no Python means no verdict, which blocks.
CLAUDE_HOOKS_NO_GUARD=1 check 0 guard "$(bash_json 'git reset --hard')"
CLAUDE_HOOKS_NO_GUARD=1 check 0 guard_nopy "$(bash_json 'git reset --hard')"
CLAUDE_HOOKS_NO_GUARD=1 check 0 guard 'not json'
check_msg guard_nopy "$(bash_json 'ls')" 'guard-bash.py: no working Python'
check_msg guard_nopy "$(bash_json 'ls')" 'CLAUDE_HOOKS_NO_GUARD=1'
# A half-copied install (the wrapper without the script) says what is wrong.
mkdir -p "$T/partial"; cp "$SRC/hooks/guard-bash.sh" "$SRC/hooks/common.sh" "$T/partial/"
partial() { bash "$T/partial/guard-bash.sh"; }
check_msg partial "$(bash_json 'ls')" 'guard-bash.py is missing'
mkdir -p "$T/bare"; cp "$SRC/hooks/guard-bash.sh" "$SRC/hooks/protect-files.sh" "$T/bare/"
bare_guard()   { bash "$T/bare/guard-bash.sh"; }
bare_protect() { bash "$T/bare/protect-files.sh"; }
check_msg bare_guard "$(bash_json 'ls')" 'common.sh is missing'
# guard-bash.py that cannot run (a half-written copy, or a Python that passes the probe and then
# crashes) is still a block whose reason names the way out, not a bare traceback.
mkdir -p "$T/torn" "$T/crashpy"; cp "$SRC/hooks/guard-bash.sh" "$SRC/hooks/common.sh" "$T/torn/"; { head -n 60 "$SRC/hooks/guard-bash.py"; printf 'def sub(\n'; } > "$T/torn/guard-bash.py"
torn() { bash "$T/torn/guard-bash.sh"; }
check_msg torn "$(bash_json 'ls')" 'CLAUDE_HOOKS_NO_GUARD=1'
printf '#!/bin/bash\n[ "$1" = -c ] && exit 0\nexit 134\n' > "$T/crashpy/python3"; chmod +x "$T/crashpy/python3"
guard_crashpy() { PATH="$T/crashpy:$PATH" guard; }
check_msg guard_crashpy "$(bash_json 'ls')" 'CLAUDE_HOOKS_NO_GUARD=1'
check_msg bare_protect '{"tool_name":"Read","cwd":"/tmp","tool_input":{"file_path":"/p/README.md"}}' 'common.sh is missing'

# guard-bash: crafted 10 KB commands get their verdict quickly (the regexes this replaced needed more
# than ten seconds for the first one), and a large heredoc is not refused for its size.
timed 2 'unclosed brackets'  "$(printf '(git push -f %.0s' $(seq 1 800)); git reset --hard"
timed 2 'layers of eval'     "$(printf 'eval %.0s' $(seq 1 2000))git reset --hard"
timed 2 'heredocs never closed' "$(printf 'cat <<X%.0s\n' $(seq 1 1400))"$'\ngit reset --hard'
timed 0 'quote characters'   "echo $(printf "\\\\'\"a\"%.0s" $(seq 1 2000))"
timed 0 'large heredoc'      "$(printf "cat > /tmp/notes.txt <<'EOF'\n"; printf 'lorem ipsum: git reset --hard, rm -rf /%.0s\n' $(seq 1 3000); printf 'EOF')"

# ---------------------------------------------------------------------------------------------
# protect-files
# ---------------------------------------------------------------------------------------------

# protect-files: blocked (the edit payload also mentions a .env path inside new_string; only file_path counts)
for f in /p/.env /p/.env.local /p/certs/server.pem /p/AuthKey_ABC123.p8 /p/package-lock.json /p/bun.lock /p/Package.resolved \
         /p/.git/config /Users/a/.ssh/config /Users/a/.secrets/token /p/Cargo.lock /p/dist.mobileprovision 'C:\\Users\\a\\proj\\.env' 'C:\\Users\\a\\proj\\.git\\config'; do
  check 2 protect "$(edit_json "$f")"
done
# protect-files: allowed
for f in /p/.env.example /p/.env.local.example /p/src/env.ts /p/package.json /p/README.md /p/Sources/Environment.swift /p/.github/workflows/ci.yml /p/Cargo.toml 'C:\\Users\\a\\proj\\src\\main.rs'; do
  check 0 protect "$(edit_json "$f")"
done

# Fixtures: real files with protected names, one of them in mixed case, and symlinks that reach them.
mkdir -p "$FX/.git" "$FAKE/.claude/hooks/anthropic-practices" "$W/cfg dir"
printf 'FAKE_KEY=not-a-secret\n' > "$FX/.env"
printf 'FAKE_KEY=not-a-secret\n' > "$FX/.Env.Staging"
printf '{}\n' > "$FAKE/.claude/settings.json"
ln -s .env "$FX/link.txt"
ln -s .git "$FX/gitdir"
ln -s "$FAKE/.claude/settings.json" "$FX/settings-link.json"

# protect-files: writing is blocked whatever the case of the name (macOS and Windows volumes ignore
# case), for a relative path (resolved against the payload's cwd), for the .git entry itself, in a
# path with spaces, and through NotebookEdit and Write.
for f in /p/.ENV /p/.Env.local /p/server.PEM /p/ID_RSA /p/Package-Lock.json /p/.GIT/config /Users/a/.SSH/authorized_keys /p/AuthKey_ABC.P8 \
         .git/config .git/hooks/pre-commit .ssh/authorized_keys .secrets/token .aws/credentials .env /p/.git /p/sub/.git \
         "$FX/.Env.Staging" "$FX/.ENV.STAGING" '/p/my project/.env' '/p/my project/.git/config'; do
  check 2 protect "$(edit_json "$f")"
done
check 2 protect "$(edit_json .env "$FX")"
check 0 protect "$(edit_json notes.txt "$FX")"
check 0 protect "$(edit_json '/p/my project/src/app.ts')"
check 2 protect "$(nb_json /p/.git/x.ipynb)"
check 2 protect "$(nb_json /p/.env)"
check 0 protect "$(nb_json /p/analysis.ipynb)"
check 2 protect "$(write_json /p/.git/hooks/pre-commit)"
check 0 protect "$(write_json /p/src/new-file.ts)"
# protect-files: a symlink gets the verdict of what it points at, also for a file that does not
# exist yet inside a linked directory, and for a link written relative to the cwd. (Git Bash on
# Windows copies instead of linking unless developer mode is on; nothing to test there.)
if [ -L "$FX/link.txt" ]; then
  for f in "$FX/link.txt" "$FX/gitdir/config" "$FX/gitdir/hooks-new-file" "$FX/settings-link.json"; do
    check 2 protect "$(edit_json "$f")"
  done
  check 2 protect "$(edit_json link.txt "$FX")"
  check 2 protect "$(write_json "$FX/gitdir/hooks/pre-commit")"
  check 2 protect "$(read_json "$FX/link.txt")"
  check 0 protect "$(read_json "$FX/gitdir/config")"
  check 0 protect "$(read_json "$FX/settings-link.json")"
  check_msg protect "$(edit_json "$FX/link.txt")" "$FX/link.txt"
fi

# protect-files: writing is blocked for the user-level Claude Code control files (settings and this
# bundle's hooks, in CLAUDE_CONFIG_DIR or else ~/.claude), for the repo's own secrets file, and for
# credential stores. A project's own .claude/settings.json stays editable, and so do the rules.
for f in "$FAKE/.claude/settings.json" "$FAKE/.claude/settings.local.json" "$FAKE/.CLAUDE/Settings.json" "$FAKE/.claude/hooks/anthropic-practices/guard-bash.py" \
         "$FAKE/.claude/hooks/anthropic-practices/new-hook.sh" "$FAKE/.config/claude-code-practices/pushover.env" \
         /Users/a/.netrc /Users/a/.git-credentials /Users/a/.config/gh/hosts.yml /Users/a/.claude/.credentials.json /Users/a/.codex/auth.json \
         /p/keys/id_ed25519_deploy /p/id_dsa /p/id_rsa.pub; do
  check 2 protect "$(edit_json "$f")"
done
for f in /p/.claude/settings.json /p/.claude/settings.local.json "$FX/.claude/settings.json" "$FAKE/.claude/rules/anthropic-practices.md" "$FAKE/.claude/CLAUDE.md" \
         /p/docs/settings.json; do
  check 0 protect "$(edit_json "$f")"
done
CLAUDE_CONFIG_DIR="$W/cfg dir" check 2 protect "$(edit_json "$W/cfg dir/settings.json")"
CLAUDE_CONFIG_DIR="$W/cfg dir/" check 2 protect "$(write_json "$W/cfg dir/hooks/anthropic-practices/protect-files.sh")"
CLAUDE_CONFIG_DIR="$W/cfg dir" check 0 protect "$(edit_json "$W/cfg dir/projects/notes.md")"
CLAUDE_CONFIG_DIR="$W/cfg dir" check 0 protect "$(edit_json "$FAKE/.claude/settings.json")"
# The installer's manifest decides which permission rules uninstall takes out, so it is a control file too.
check 2 protect "$(edit_json "$FAKE/.claude/anthropic-practices.manifest.json")"
check 0 protect "$(read_json "$FAKE/.claude/anthropic-practices.manifest.json")"
CLAUDE_CONFIG_DIR="$W/cfg dir" check 2 protect "$(write_json "$W/cfg dir/anthropic-practices.manifest.json")"
check 0 protect "$(edit_json /p/.claude/anthropic-practices.manifest.json)"
# Templates with a stage in the name, and backups of private keys outside ~/.ssh
for f in /p/.env.development.sample /p/.env.staging.template; do
  check 0 protect "$(edit_json "$f")"; check 0 protect "$(read_json "$f")"
done
for f in /Users/a/Downloads/id_rsa.bak /Users/a/Downloads/id_ed25519.old /p/keys/id_ecdsa_deploy.orig /p/ID_DSA.Backup; do
  check 2 protect "$(read_json "$f")"
done

# protect-files: Read is blocked for secrets only
for f in /p/.env /p/.env.local /p/.ENV /p/certs/server.pem /p/AuthKey_ABC123.p8 /p/release.keystore /p/id_rsa /p/keys/id_ed25519_deploy /Users/a/.ssh/id_ed25519 \
         /Users/a/.ssh/work_laptop /p/.secrets/token /Users/a/.gnupg/secring.gpg /Users/a/.aws/credentials "$FAKE/.config/claude-code-practices/pushover.env" \
         /Users/a/.netrc /Users/a/.git-credentials /Users/a/.config/gh/hosts.yml /Users/a/.claude/.credentials.json /Users/a/.codex/auth.json \
         "$FX/.Env.Staging" 'C:\\Users\\a\\proj\\.env'; do
  check 2 protect "$(read_json "$f")"
done
for f in /p/.env.example /p/.env.sample /p/.env.template /p/.env.local.example /p/package-lock.json /p/Cargo.lock /p/.git/config /p/.git/HEAD \
         "$FAKE/.claude/settings.json" "$FAKE/.claude/settings.local.json" "$FAKE/.claude/hooks/anthropic-practices/guard-bash.py" \
         /Users/a/.ssh/id_ed25519.pub /Users/a/.ssh/known_hosts /Users/a/.ssh/config /Users/a/.ssh/authorized_keys /p/id_rsa.pub /p/src/id_rsa_parser.ts \
         /p/dist.mobileprovision /p/README.md /p/src/env.ts; do
  check 0 protect "$(read_json "$f")"
done

# protect-files fails closed, narrowly: a payload it cannot read is blocked and the reason names the
# way out; a payload with no path field for its tool is none of its business.
for j in 'not json' '' '{"tool_name":"Read","tool_input":{"file_path":"/p/a.ts"' '{"tool_name":"Read","tool_input":"/p/.env"}' '{"tool_name":"Read","tool_input":{"file_path":["/p/.env"]}}' '[]'; do
  check 2 protect "$j"
done
check_msg protect 'not json' 'CLAUDE_HOOKS_NO_PROTECT=1'
check 0 protect '{"tool_name":"Read","cwd":"/tmp","tool_input":{}}'
check 0 protect '{"tool_name":"Edit","cwd":"/tmp"}'
check 0 protect '{"tool_name":"Read","cwd":"/tmp","tool_input":{"pattern":"x","path":"/p/.env"}}'
CLAUDE_HOOKS_NO_PROTECT=1 check 0 protect "$(edit_json /p/.env)"
CLAUDE_HOOKS_NO_PROTECT=1 check 0 protect 'not json'
# The reasons say what to do instead.
check_msg protect "$(read_json /p/.env)" '.env.example'
check_msg protect "$(edit_json /p/package-lock.json)" 'Run the package manager'
check_msg protect "$(edit_json "$FAKE/.claude/settings.json")" 'CLAUDE_HOOKS_NO_PROTECT=1'

# protect-files without Python: the grep fallback still finds the path and the tool, so the same
# rules apply to the path as given (symlinks are not resolved on this route).
for f in /p/.env /p/.ENV /p/package-lock.json .git/config "$FAKE/.claude/settings.json" 'C:\\Users\\a\\proj\\.env'; do
  check 2 protect_nopy "$(edit_json "$f")"
done
check 2 protect_nopy "$(nb_json /p/.git/x.ipynb)"
check 2 protect_nopy "$(read_json /p/.env)"
check 0 protect_nopy "$(read_json /p/package-lock.json)"
check 0 protect_nopy "$(read_json /p/.git/config)"
check 0 protect_nopy "$(edit_json /p/src/app.ts)"
# ...also when HOME ends in a slash, which no realpath tidies up on this route
protect_nopy_slash() { PATH="$T/nopy:$PATH" HOME="$FAKE/" bash "$SRC/hooks/protect-files.sh"; }
check 2 protect_nopy_slash "$(edit_json "$FAKE/.claude/settings.json")"
check 2 protect_nopy "$(edit_json "$FAKE//.claude/settings.json")"

# json_str: python path and grep fallback agree on ordinary input
j='{"tool_input":{"file_path":"/p/a b/c.ts","old_string":"\"file_path\": \"/p/.env\""}}'
a=$(printf '%s' "$j" | json_str file_path)
b=$(printf '%s' "$j" | bash -c '. "$1/hooks/common.sh"; find_py() { return 1; }; json_str file_path' _ "$SRC")
if [ "$a" = "/p/a b/c.ts" ] && [ "$b" = "/p/a b/c.ts" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL json_str: python='$a' grep='$b'"; fi

# settings.hooks.json: the file guard also sees Read and NotebookEdit, the two guards (and only they)
# block when they fail to run, and only permission prompts reach notify.sh
if $PY -c '
import json, sys
hooks = json.load(open(sys.argv[1]))["hooks"]
name = lambda handler: handler["command"].rstrip("\"").rsplit("/", 1)[-1]
matcher = {name(h): g.get("matcher") for groups in hooks.values() for g in groups for h in g["hooks"]}
blocking = sorted(name(h) for groups in hooks.values() for g in groups for h in g["hooks"] if h.get("onFailure") == "block")
assert matcher["protect-files.sh"] == "Read|Edit|Write|NotebookEdit", matcher
assert matcher["guard-bash.sh"] == "Bash", matcher
assert matcher["notify.sh"] == "permission_prompt", matcher
assert blocking == ["guard-bash.sh", "protect-files.sh"], blocking
' "$SRC/settings.hooks.json" >/dev/null 2>&1; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL settings.hooks.json: matchers or onFailure are not as expected"; fi

# the other hooks must never fail
check 0 format "$(edit_json /nonexistent/file.ts)"
check 0 format "$(edit_json "$SRC/README.md")"
check 0 reground '{"hook_event_name":"SessionStart","source":"compact","cwd":"/tmp"}'

# notify: runs against a throwaway HOME and a stand-in curl that records its arguments,
# so the self-test never sends a real push, even on a machine where Pushover is configured.
mkdir -p "$T/home/.config/claude-code-practices" "$T/bin"
printf '#!/bin/bash\nprintf "%%s\\n" "$@" > "$CURL_ARGS"\n' > "$T/bin/curl"; chmod +x "$T/bin/curl"
notify() { HOME="$T/home" PATH="$T/bin:$PATH" CURL_ARGS="$T/args" bash "$SRC/hooks/notify.sh"; }
# not configured: exits 0 without calling curl
check 0 notify '{"hook_event_name":"Notification","notification_type":"idle_prompt","cwd":"/tmp"}'
if [ ! -e "$T/args" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL notify: called curl with no pushover.env"; fi
# configured: the title starts with the machine label, and no value goes through -F
# (with -F, a value starting with @ or < makes curl upload a local file)
printf 'PUSHOVER_TOKEN=t\nPUSHOVER_USER=u\nMACHINE_LABEL="Test Mac"\n' > "$T/home/.config/claude-code-practices/pushover.env"
check 0 notify '{"hook_event_name":"Notification","message":"@/etc/hosts","cwd":"/work/proj"}'
if grep -qx 'title=Test Mac - Claude Code: proj' "$T/args" 2>/dev/null && grep -qx 'message=@/etc/hosts' "$T/args" && ! grep -qx -e '-F' "$T/args"; then
  pass=$((pass+1))
else
  fail=$((fail+1)); echo "FAIL notify: curl got: $(grep -E '^(title|message)=|^-F$' "$T/args" 2>/dev/null | tr '\n' '|')"
fi
# idle_prompt (Claude finished a turn) is never pushed; a permission prompt is.
idle='{"hook_event_name":"Notification","notification_type":"idle_prompt","message":"Claude is waiting for your input","cwd":"/work/proj"}'
rm -f "$T/args"; check 0 notify "$idle"
if [ ! -e "$T/args" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL notify: pushed on idle_prompt"; fi
rm -f "$T/args"; check 0 notify "${idle/idle_prompt/permission_prompt}"
if [ -e "$T/args" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL notify: no push on permission_prompt"; fi
rm -rf "$T"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
