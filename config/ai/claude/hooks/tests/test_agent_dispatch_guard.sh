#!/usr/bin/env bash
# agent-dispatch-guard.py 的回歸測試：裸名 shoal role、shoal:* 帶 model 回 deny，其餘無輸出。
# HOOK 可用環境變數覆寫（teeth check 用）。
set -u
HOOK=${HOOK:-"$(cd "$(dirname "$0")/.." && pwd)/agent-dispatch-guard.py"}
command -v jq >/dev/null 2>&1 || { echo "FAIL 需要 jq"; exit 1; }
fail=0; n=0
run() { # name expect(deny|none) tool_input-json
  n=$((n + 1))
  out=$(printf '{"tool_name":"Agent","tool_input":%s}' "$3" | python3 "$HOOK" 2>/dev/null); rc=$?
  dec=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)
  text=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)
  ok=0
  if [ "$2" = none ]; then [ -z "$out" ] && ok=1; else [ "$dec" = "$2" ] && printf '%s' "$text" | grep -q 'agent-dispatch-guard' && ok=1; fi
  [ $rc = 0 ] || ok=0
  [ $ok = 1 ] || { echo "FAIL $1 expect=$2 rc=$rc dec=$dec out=$out"; fail=1; }
}

for r in scout applier executor verifier plan-critic security-reviewer security-executor watcher researcher; do
  run "bare_$r" deny "{\"subagent_type\":\"$r\",\"prompt\":\"x\"}"
done
run shoal_with_model deny '{"subagent_type":"shoal:executor","model":"opus","prompt":"x"}'
run shoal_with_haiku deny '{"subagent_type":"shoal:scout","model":"haiku","prompt":"x"}'

run shoal_plain none '{"subagent_type":"shoal:executor","prompt":"x"}'
run shoal_empty_model none '{"subagent_type":"shoal:executor","model":"","prompt":"x"}'
run general_purpose_model none '{"subagent_type":"general-purpose","model":"haiku","prompt":"x"}'
run neon none '{"subagent_type":"neon","prompt":"x"}'
run codex none '{"subagent_type":"codex","prompt":"x"}'
run no_subagent none '{"prompt":"x"}'
run bare_lookalike none '{"subagent_type":"executor-helper","prompt":"x"}'

# 大小寫與前後空白
run case_upper_bare deny '{"subagent_type":"Executor","prompt":"x"}'
run case_mixed_bare deny '{"subagent_type":"Plan-Critic","prompt":"x"}'
run space_leading deny '{"subagent_type":" Executor","prompt":"x"}'
run space_trailing deny '{"subagent_type":"scout ","prompt":"x"}'
run tab_newline deny '{"subagent_type":"\tVERIFIER\n","prompt":"x"}'
run case_upper_shoal_model deny '{"subagent_type":"SHOAL:executor","model":"opus","prompt":"x"}'
run case_shoal_space_model deny '{"subagent_type":" Shoal:Scout ","model":"haiku","prompt":"x"}'
run case_upper_shoal_plain none '{"subagent_type":"SHOAL:executor","prompt":"x"}'
run case_lookalike none '{"subagent_type":"Executor-Helper","prompt":"x"}'

n=$((n + 1))
out=$(printf 'not json' | python3 "$HOOK" 2>/dev/null); rc=$?
{ [ -z "$out" ] && [ $rc = 0 ]; } || { echo "FAIL bad_json rc=$rc out=$out"; fail=1; }
[ $fail = 0 ] && echo "all passed ($n cases)"; exit $fail
