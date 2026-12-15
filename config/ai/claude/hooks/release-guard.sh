#!/usr/bin/env bash
# 發版類指令（gh release create、gh api releases POST、npm|pnpm|yarn|bun|cargo publish、twine upload、
# git push --tags / --mirror 與其唯一前綴、refs/tags/ 萬用字元）一律 deny；
# 包在不透明執行（管線接 shell、ssh、python -c、npx、find -exec 等）裡又出現這些關鍵字也 deny。
# 規格原本寫 ask，但 bypassPermissions 下 ask 會被略過（Claude Code 2.1.281 實測），所以用 deny，
# 訊息要求使用者自己執行或明確授權。判斷交給 shell_cmd.py：它會略過 heredoc 與引號內文字、
# 前綴（env、time、nohup、xargs 等）、絕對路徑，並展開 bash -c、$( )。沒有 python3 或 helper 出錯時 deny。

_RELEASE_PY=${BASH_SOURCE[0]%/*}/shell_cmd.py
[[ ${BASH_SOURCE[0]} == */* ]] || _RELEASE_PY=./shell_cmd.py

guard_release() {
  set -uo pipefail
  [[ $cmd == *release* || $cmd == *publish* || $cmd == *twine* || $cmd == *push* || $cmd == *base64* ]] || exit 0
  local why rc=0
  if command -v python3 >/dev/null 2>&1; then
    why=$(printf '%s' "$cmd" | python3 "$_RELEASE_PY" release 2>/dev/null) || rc=$?
  else
    rc=127
  fi
  if [ $rc -ne 0 ]; then
    why="無法解析指令（python3 或 shell_cmd.py 不可用）"
  elif [ -z "$why" ]; then
    exit 0
  fi
  jq -n --arg w "$why" '{
    "hookSpecificOutput": {
      "hookEventName": "PreToolUse",
      "permissionDecision": "deny",
      "permissionDecisionReason": ("release guard: 發版指令（" + $w + "）不由 agent 執行。請使用者自己執行，或由使用者明確授權後再做")
    }
  }'
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  command -v jq >/dev/null 2>&1 || exit 0
  input=$(cat)
  cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)
  [ -z "$cmd" ] && exit 0
  guard_release
fi
