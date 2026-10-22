#!/bin/bash
# PreToolUse hook (matcher: Edit|Write), user scope.
# Blocks Claude's file-editing tools on secrets, signing keys, git internals, and generated lockfiles.
# Exit 2 = blocked; the reason on stderr is shown to Claude. Exit 0 = no opinion.
# Bash commands are not affected, so package managers can still rewrite lockfiles.
# Set CLAUDE_HOOKS_NO_PROTECT=1 to turn this off for a session.

[ -n "${CLAUDE_HOOKS_NO_PROTECT:-}" ] && exit 0
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

FILE=$(json_str file_path)
[ -n "$FILE" ] || exit 0
FILE="${FILE//\\//}"
BASE=$(basename "$FILE")

deny() { echo "Blocked by protect-files.sh: $1" >&2; exit 2; }

case "$BASE" in
  .env.example|.env.sample|.env.template|.env.*.example) exit 0 ;;
  .env|.env.*) deny "$FILE holds secrets. Edit .env.example and tell the user which variable to set." ;;
  *.pem|*.key|*.p12|*.p8|*.mobileprovision|*.keystore|*.jks|*.pfx|id_rsa*|id_ed25519*|id_ecdsa*) deny "$FILE is a credential or signing key." ;;
  package-lock.json|bun.lock|bun.lockb|yarn.lock|pnpm-lock.yaml|Cargo.lock|Package.resolved|poetry.lock|uv.lock|Gemfile.lock|composer.lock|Podfile.lock) deny "$BASE is generated. Run the package manager instead of editing it by hand." ;;
esac

case "$FILE" in
  */.git/*|*/.ssh/*|*/.secrets/*|*/.gnupg/*|*/.aws/credentials) deny "$FILE is inside a protected directory." ;;
esac

exit 0
