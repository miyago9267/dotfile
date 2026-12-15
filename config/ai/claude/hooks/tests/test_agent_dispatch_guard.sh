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

# --- R15：prompt 語言 ---
run en_prompt deny '{"subagent_type":"shoal:executor","prompt":"Please fix the failing tests in the repository and report the result back to me."}'
run simplified_prompt deny '{"subagent_type":"shoal:scout","prompt":"这个问题需要在设置里确认配置，请处理。"}'
run zh_prompt_ok none '{"subagent_type":"shoal:executor","prompt":"請修好 tests/test_a.sh 的失敗案例，跑 bash tests/run-all.sh 驗證。"}'
run zh_prompt_with_code none '{"subagent_type":"shoal:executor","prompt":"修好測試。\n\n```\nthis is a long english code block line with many words\n```"}'
run general_en_prompt deny '{"subagent_type":"general-purpose","prompt":"Please summarize the repository structure and list the entry points."}'
n=$((n + 1))
out=$(printf '%s' '{"tool_name":"Agent","agent_id":"sub1","tool_input":{"subagent_type":"shoal:scout","prompt":"Please summarize the repository structure and list the entry points."}}' | python3 "$HOOK" 2>/dev/null)
[ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty')" = deny ] || { echo "FAIL r15_subagent_caller out=$out"; fail=1; }

# --- R16：UNAVAILABLE 之後同一個 agent 不能再派 ---
HOME_SAVE=$HOME; export HOME; HOME=$(mktemp -d)
post() { printf '%s' "$1" | python3 "$HOOK" post 2>/dev/null; }
pre() { printf '%s' "$1" | python3 "$HOOK" 2>/dev/null; }
n=$((n + 1))
D='{"tool_name":"Agent","session_id":"s16","tool_input":{"subagent_type":"neon","prompt":"唯讀查一下"}}'
[ -z "$(pre "$D")" ] || { echo "FAIL r16_before_unavailable"; fail=1; }
post '{"tool_name":"Agent","session_id":"s16","tool_input":{"subagent_type":"neon","prompt":"x"},"tool_response":{"content":[{"type":"text","text":"NEON_UNAVAILABLE: no cli"}]}}'
out=$(pre "$D")
{ [ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty')" = deny ] && printf '%s' "$out" | grep -q 'shoal:verifier'; } || { echo "FAIL r16_neon_denied out=$out"; fail=1; }
[ -z "$(pre '{"tool_name":"Agent","session_id":"s16","tool_input":{"subagent_type":"codex","prompt":"唯讀查一下"}}')" ] || { echo "FAIL r16_codex_unaffected"; fail=1; }
[ -z "$(pre '{"tool_name":"Agent","session_id":"other","tool_input":{"subagent_type":"neon","prompt":"唯讀查一下"}}')" ] || { echo "FAIL r16_other_session"; fail=1; }
post '{"tool_name":"Agent","session_id":"s16","tool_input":{"subagent_type":"codex","prompt":"x"},"tool_response":"CODEX_UNAVAILABLE"}'
out=$(pre '{"tool_name":"Agent","session_id":"s16","tool_input":{"subagent_type":"codex","prompt":"唯讀查一下"}}')
printf '%s' "$out" | grep -q 'shoal:executor' || { echo "FAIL r16_codex_fallback out=$out"; fail=1; }
# 別的 agent 回報裡引用字樣不算
post '{"tool_name":"Agent","session_id":"s16b","tool_input":{"subagent_type":"shoal:scout","prompt":"x"},"tool_response":"文件提到 NEON_UNAVAILABLE"}'
[ -z "$(pre '{"tool_name":"Agent","session_id":"s16b","tool_input":{"subagent_type":"neon","prompt":"唯讀查一下"}}')" ] || { echo "FAIL r16_quote_not_recorded"; fail=1; }
post 'not json'
rm -rf "$HOME"; HOME=$HOME_SAVE

n=$((n + 1))
out=$(printf 'not json' | python3 "$HOOK" 2>/dev/null); rc=$?
{ [ -z "$out" ] && [ $rc = 0 ]; } || { echo "FAIL bad_json rc=$rc out=$out"; fail=1; }
[ $fail = 0 ] && echo "all passed ($n cases)"; exit $fail
