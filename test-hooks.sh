#!/bin/bash
# Pipes sample tool calls through the hooks and checks the verdicts.
# Exit 2 means blocked, exit 0 means allowed. Run from anywhere: bash test-hooks.sh
set -u
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SRC/hooks/common.sh"
PY=$(find_py) || { echo "python not found; cannot run tests"; exit 1; }
pass=0; fail=0

guard()   { bash "$SRC/hooks/guard-bash.sh"; }
protect() { bash "$SRC/hooks/protect-files.sh"; }
format()  { bash "$SRC/hooks/format-on-edit.sh"; }
reground(){ bash "$SRC/hooks/reground.sh"; }

check() { # check <expected-exit> <hook> <json>
  local want="$1" hook="$2" json="$3" got
  printf '%s' "$json" | "$hook" >/dev/null 2>&1; got=$?
  if [ "$got" = "$want" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $hook: expected exit $want, got $got for $json"; fi
}
bash_json() { printf '{"tool_name":"Bash","cwd":"/tmp","tool_input":{"command":%s}}' "$(printf '%s' "$1" | $PY -c 'import json,sys; print(json.dumps(sys.stdin.read()))')"; }
edit_json() { printf '{"tool_name":"Edit","cwd":"/tmp","tool_input":{"file_path":"%s","old_string":"x","new_string":"see \\"file_path\\": \\"/p/.env\\" in docs"}}' "$1"; }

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
check 0 guard '{"tool_name":"Bash","tool_input":{}}'
check 0 guard 'not json'

# protect-files: blocked (the edit payload also mentions a .env path inside new_string; only file_path counts)
for f in /p/.env /p/.env.local /p/certs/server.pem /p/AuthKey_ABC123.p8 /p/package-lock.json /p/bun.lock /p/Package.resolved \
         /p/.git/config /Users/a/.ssh/config /Users/a/.secrets/token /p/Cargo.lock /p/dist.mobileprovision 'C:\\Users\\a\\proj\\.env' 'C:\\Users\\a\\proj\\.git\\config'; do
  check 2 protect "$(edit_json "$f")"
done
# protect-files: allowed
for f in /p/.env.example /p/.env.local.example /p/src/env.ts /p/package.json /p/README.md /p/Sources/Environment.swift /p/.github/workflows/ci.yml /p/Cargo.toml 'C:\\Users\\a\\proj\\src\\main.rs'; do
  check 0 protect "$(edit_json "$f")"
done

# json_str: python path and grep fallback agree on ordinary input
j='{"tool_input":{"file_path":"/p/a b/c.ts","old_string":"\"file_path\": \"/p/.env\""}}'
a=$(printf '%s' "$j" | json_str file_path)
b=$(printf '%s' "$j" | bash -c '. "$1/hooks/common.sh"; find_py() { return 1; }; json_str file_path' _ "$SRC")
if [ "$a" = "/p/a b/c.ts" ] && [ "$b" = "/p/a b/c.ts" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL json_str: python='$a' grep='$b'"; fi

# the other hooks must never fail
check 0 format "$(edit_json /nonexistent/file.ts)"
check 0 format "$(edit_json "$SRC/README.md")"
check 0 reground '{"hook_event_name":"SessionStart","source":"compact","cwd":"/tmp"}'

# notify: runs against a throwaway HOME and a stand-in curl that records its arguments,
# so the self-test never sends a real push, even on a machine where Pushover is configured.
T=$(mktemp -d)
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
