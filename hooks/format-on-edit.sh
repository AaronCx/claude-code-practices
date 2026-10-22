#!/bin/bash
# PostToolUse hook (matcher: Edit|Write), user scope.
# Formats the file Claude just edited with the project's own formatter, if the project has one
# configured. Silent no-op otherwise. Never blocks, never fails the edit.
# Set CLAUDE_HOOKS_NO_FORMAT=1 to turn this off for a session.

[ -n "${CLAUDE_HOOKS_NO_FORMAT:-}" ] && exit 0
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

FILE=$(json_str file_path)
[ -n "$FILE" ] && [ -f "$FILE" ] || exit 0

ROOT=$(cd "$(dirname "$FILE")" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null)
ROOT="${ROOT:-${CLAUDE_PROJECT_DIR:-$(dirname "$FILE")}}"
cd "$ROOT" 2>/dev/null || exit 0

has() { command -v "$1" >/dev/null 2>&1; }
exists_any() { for f in "$@"; do [ -e "$f" ] && return 0; done; return 1; }
run() { "$@" >/dev/null 2>&1; }

case "$FILE" in
  *.ts|*.tsx|*.js|*.jsx|*.mjs|*.cjs|*.json|*.jsonc|*.css|*.scss|*.html|*.vue|*.svelte|*.astro|*.md|*.mdx|*.yaml|*.yml|*.graphql)
    if exists_any biome.json biome.jsonc; then
      if [ -x node_modules/.bin/biome ]; then run node_modules/.bin/biome format --write "$FILE"
      elif has biome; then run biome format --write "$FILE"; fi
    elif exists_any .prettierrc .prettierrc.json .prettierrc.yaml .prettierrc.yml .prettierrc.toml .prettierrc.js .prettierrc.cjs .prettierrc.mjs prettier.config.js prettier.config.cjs prettier.config.mjs \
      || { [ -f package.json ] && grep -q '"prettier"' package.json; }; then
      if [ -x node_modules/.bin/prettier ]; then run node_modules/.bin/prettier --write --ignore-unknown "$FILE"
      elif has prettier; then run prettier --write --ignore-unknown "$FILE"; fi
    fi ;;
  *.swift)
    if exists_any .swiftformat && has swiftformat; then run swiftformat "$FILE"
    elif exists_any .swift-format && has swift-format; then run swift-format format -i "$FILE"; fi ;;
  *.rs)
    if exists_any Cargo.toml && has rustfmt; then
      ED=$(grep -oE 'edition\s*=\s*"[0-9]+"' Cargo.toml 2>/dev/null | head -1 | grep -oE '[0-9]+')
      run rustfmt --edition "${ED:-2021}" "$FILE"
    fi ;;
  *.go)
    has gofmt && run gofmt -w "$FILE" ;;
  *.py)
    if exists_any ruff.toml .ruff.toml || { [ -f pyproject.toml ] && grep -q 'tool\.ruff' pyproject.toml; }; then
      has ruff && run ruff format "$FILE"
    elif [ -f pyproject.toml ] && grep -q 'tool\.black' pyproject.toml; then
      has black && run black -q "$FILE"
    fi ;;
  *.cs)
    if exists_any .editorconfig && has dotnet && exists_any ./*.csproj ./*.sln; then run dotnet format --include "$FILE"; fi ;;
esac

exit 0
