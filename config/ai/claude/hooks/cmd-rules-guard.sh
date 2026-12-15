#!/usr/bin/env bash
# PreToolUse(Bash)：agent-secret run 後面不得印出環境（R12）、agent-secret put|rm|delete|set 不由 agent 執行（R13）、
# 只為了等待的背景指令與前景長 sleep（R14）、codex exec 的危險 sandbox 與 scratchpad 外的實作 --cd（codex-agy-routing R3）。判斷交給 cmd_rules.py（用 shell_cmd.py 解析 wrapper、bash -c、xargs）。
# 全部 deny（SPEC R35 不回 ask），訊息都帶 agent 自己能走的路（R29）。
# 只有指令字串可能命中時才呼叫 helper；沒有 python3 或 helper 出錯時 deny（比照 release-guard、git-add-guard）。
# 不含相關字樣的指令照常放行，不因 python3 壞掉卡住整台機器。

_CMDRULES_PY=${BASH_SOURCE[0]%/*}/cmd_rules.py
[[ ${BASH_SOURCE[0]} == */* ]] || _CMDRULES_PY=./cmd_rules.py

guard_cmd_rules() {
  set -uo pipefail
  [[ $cmd == *agent-secret* || $cmd == *codex* || $cmd == *sleep* || $cmd == *tail* || $cmd == *watch* ]] || exit 0
  local bg=0 why="" rc=0
  [ "$(printf '%s' "${INPUT:-}" | jq -r '.tool_input.run_in_background // false' 2>/dev/null)" = true ] && bg=1
  if command -v python3 >/dev/null 2>&1; then
    why=$(printf '%s' "$cmd" | python3 "$_CMDRULES_PY" "$bg" 2>/dev/null) || rc=$?
  else
    rc=127
  fi
  [ $rc = 0 ] && [ -z "$why" ] && exit 0
  [ $rc = 0 ] || why="規則檢查程式出錯，請改寫成較單純的指令後重試"
  jq -n --arg w "$why" '{
    "hookSpecificOutput": {
      "hookEventName": "PreToolUse",
      "permissionDecision": "deny",
      "permissionDecisionReason": ("cmd-rules guard: " + $w)
    }
  }'
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  command -v jq >/dev/null 2>&1 || exit 0
  INPUT=$(cat)
  cmd=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)
  [ -z "$cmd" ] && exit 0
  guard_cmd_rules
fi
