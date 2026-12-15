#!/usr/bin/env bash
# pre-bash.sh dispatcher 的測試：R1 沒有 jq 時 deny；有 jq 時照常；R9、R11 經由 dispatcher 生效。
set -u
HOOK="$(cd "$(dirname "$0")/.." && pwd)/pre-bash.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
mkdir -p "$T/nojq"; ln -s "$(command -v bash)" "$T/nojq/bash"
payload() { printf '{"tool_input":{"command":%s},"cwd":"%s"}' "$(printf '%s' "$1" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))')" "$T"; }
dec() { python3 -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["permissionDecision"])' 2>/dev/null; }

out=$(payload 'ls' | env PATH="$T/nojq" "$T/nojq/bash" "$HOOK" 2>/dev/null)
[ "$(printf '%s' "$out" | dec)" = deny ] && printf '%s' "$out" | grep -q 'jq' || { echo "FAIL no_jq_deny out=$out"; fail=1; }
out=$(payload 'ls' | bash "$HOOK" 2>/dev/null)
[ -z "$out" ] || { echo "FAIL with_jq_plain_allow out=$out"; fail=1; }
out=$(payload 'git add .ai/CURRENT.md' | bash "$HOOK" 2>/dev/null)
[ "$(printf '%s' "$out" | dec)" = deny ] || { echo "FAIL ai_add_via_dispatcher out=$out"; fail=1; }
out=$(payload 'npm publish' | bash "$HOOK" 2>/dev/null)
[ "$(printf '%s' "$out" | dec)" = deny ] || { echo "FAIL release_via_dispatcher out=$out"; fail=1; }
[ $fail = 0 ] && echo "all passed"; exit $fail
