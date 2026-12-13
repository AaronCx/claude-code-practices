#!/bin/bash
# Shared helpers for the anthropic-practices hooks. Sourced, not executed.

# Print the name of a working Python interpreter. On Windows, "python3" is often a Microsoft
# Store stub that opens the Store instead of running, so each candidate is checked by running it.
find_py() {
  local c
  for c in python3 python; do
    if command -v "$c" >/dev/null 2>&1 && "$c" -c "pass" >/dev/null 2>&1; then
      echo "$c"; return 0
    fi
  done
  if command -v py >/dev/null 2>&1 && py -3 -c "pass" >/dev/null 2>&1; then
    echo "py -3"; return 0
  fi
  return 1
}

# json_str KEY < json : print the string value of tool_input.KEY (or top-level KEY).
# Uses Python when available; otherwise a grep that handles ordinary paths and messages.
json_str() {
  local key="$1" input py
  input=$(cat)
  py=$(find_py) || py=""
  if [ -n "$py" ]; then
    printf '%s' "$input" | $py -c '
import json, sys
k = sys.argv[1]
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
v = (d.get("tool_input") or {}).get(k)
if v is None:
    v = d.get(k)
if isinstance(v, str):
    print(v)
' "$key"
  else
    printf '%s' "$input" | grep -o "\"$key\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -1 \
      | sed -e 's/^"[^"]*"[[:space:]]*:[[:space:]]*"//' -e 's/"$//' -e 's/\\\\/\\/g'
  fi
}
