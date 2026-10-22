#!/bin/bash
# Notification hook (matcher: permission_prompt|idle_prompt), user scope.
# Pushes "Claude Code needs you" to your phone through Pushover, the equivalent of the desktop
# notifications the Claude Code team uses, for a machine with no screen in front of you.
# No-op unless ~/.config/claude-code-practices/pushover.env exists and defines:
#   PUSHOVER_TOKEN=...   (an application token from pushover.net)
#   PUSHOVER_USER=...    (your user key)

CFG="$HOME/.config/claude-code-practices/pushover.env"
[ -f "$CFG" ] || exit 0
# shellcheck disable=SC1090
. "$CFG"
[ -n "${PUSHOVER_TOKEN:-}" ] && [ -n "${PUSHOVER_USER:-}" ] || exit 0
command -v curl >/dev/null 2>&1 || exit 0
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

INPUT=$(cat)
MSG=$(printf '%s' "$INPUT" | json_str message)
[ -n "$MSG" ] || MSG=$(printf '%s' "$INPUT" | json_str notification_type)
DIR=$(basename "$(printf '%s' "$INPUT" | json_str cwd)" 2>/dev/null)

curl -s --max-time 5 \
  -F "token=$PUSHOVER_TOKEN" -F "user=$PUSHOVER_USER" \
  -F "title=Claude Code${DIR:+: $DIR}" -F "message=${MSG:-needs your attention}" \
  https://api.pushover.net/1/messages.json >/dev/null 2>&1
exit 0
