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
out=$(payload 'agent-secret run N -- echo $X' | bash "$HOOK" 2>/dev/null)
[ "$(printf '%s' "$out" | dec)" = deny ] && printf '%s' "$out" | grep -q 'R12' || { echo "FAIL r12_via_dispatcher out=$out"; fail=1; }
out=$(payload 'sleep 30' | bash "$HOOK" 2>/dev/null)
[ "$(printf '%s' "$out" | dec)" = deny ] || { echo "FAIL r14_via_dispatcher out=$out"; fail=1; }
ms() { python3 -c 'import time;print(int(time.time()*1000))'; }
# 病態輸入：2500 個反斜線空白（secret-guard 的 ${x//\\/ } 曾要 6 秒），整體要在 3000 毫秒內
big="echo $(printf '\\ %.0s' $(seq 2500))"
s0=$(ms); out=$(payload "$big" | bash "$HOOK" 2>/dev/null); el=$(($(ms) - s0))
[ "$el" -lt 3000 ] && [ -z "$out" ] || { echo "FAIL pathological_slow el=${el}ms out=$out"; fail=1; }
s0=$(ms); out=$(payload "npm publish $(printf '\\ %.0s' $(seq 2500))" | bash "$HOOK" 2>/dev/null); el=$(($(ms) - s0))
[ "$el" -lt 3000 ] && [ "$(printf '%s' "$out" | dec)" = deny ] || { echo "FAIL pathological_publish el=${el}ms"; fail=1; }
# 整體逾時保險：把 release-guard 換成會睡的版本，PRE_BASH_TIMEOUT=1 要 deny 並說明太長或太複雜
mkdir -p "$T/slow"; cp "$(dirname "$HOOK")"/*.sh "$T/slow/"
printf 'guard_release() { sleep 5; }\n' >"$T/slow/release-guard.sh"
s0=$SECONDS; out=$(payload 'ls' | PRE_BASH_TIMEOUT=1 bash "$T/slow/pre-bash.sh" 2>/dev/null); el=$((SECONDS - s0))
[ "$el" -lt 4 ] && [ "$(printf '%s' "$out" | dec)" = deny ] && printf '%s' "$out" | grep -q '拆成較短' || { echo "FAIL timeout_deny el=${el}s out=$out"; fail=1; }
[ $fail = 0 ] && echo "all passed"; exit $fail
