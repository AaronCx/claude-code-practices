#!/bin/bash
# Notification hook (matcher: permission_prompt|idle_prompt), user scope.
# Pushes "Claude Code needs you" to your phone through Pushover, the equivalent of the desktop
# notifications the Claude Code team uses, for a machine with no screen in front of you.
# It pushes when Claude needs an approval. It does not push just because Claude finished a turn.
# No-op unless ~/.config/claude-code-practices/pushover.env exists and defines:
#   PUSHOVER_TOKEN=...   (an application token from pushover.net)
#   PUSHOVER_USER=...    (your user key)
#   MACHINE_LABEL=...    (optional, e.g. "MacBook Air": starts the title, to tell your machines apart)

CFG="$HOME/.config/claude-code-practices/pushover.env"
[ -f "$CFG" ] || exit 0
# shellcheck disable=SC1090
. "$CFG"
[ -n "${PUSHOVER_TOKEN:-}" ] && [ -n "${PUSHOVER_USER:-}" ] || exit 0
command -v curl >/dev/null 2>&1 || exit 0
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

INPUT=$(cat)
TYPE=$(printf '%s' "$INPUT" | json_str notification_type)
MSG=$(printf '%s' "$INPUT" | json_str message)
[ -n "$MSG" ] || MSG="$TYPE"
DIR=$(basename "$(printf '%s' "$INPUT" | json_str cwd)" 2>/dev/null)

# idle_prompt (Claude finished a turn about a minute ago and you have not typed) is never pushed:
# finishing a turn is not a reason to interrupt you. The hook pushes for approvals only. When
# Claude needs something else from you, or has a major update, it sends that push itself.
[ "$TYPE" = idle_prompt ] && exit 0

# --form-string, not -F: with -F a value that starts with @ or < makes curl upload a local file.
curl -s --max-time 5 \
  --form-string "token=$PUSHOVER_TOKEN" --form-string "user=$PUSHOVER_USER" \
  --form-string "title=${MACHINE_LABEL:+$MACHINE_LABEL - }Claude Code${DIR:+: $DIR}" \
  --form-string "message=${MSG:-needs your attention}" \
  https://api.pushover.net/1/messages.json >/dev/null 2>&1
exit 0
