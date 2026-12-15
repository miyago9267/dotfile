#!/usr/bin/env bash
# git add 的兩條規則：不准 stage 全部（. / -A / --all / -u），也不准 stage 或 commit .ai/。
# 判斷交給 shell_cmd.py：略過 heredoc 與引號內文字、前綴與 bash -c，追蹤 cd .ai 與 git -C .ai，
# .ai 的 glob 寫法（.a?）也算。沒有 python3 或 helper 出錯時 deny。

_GITADD_PY=${BASH_SOURCE[0]%/*}/shell_cmd.py
[[ ${BASH_SOURCE[0]} == */* ]] || _GITADD_PY=./shell_cmd.py

guard_git_add() {
  set -uo pipefail
  [[ $cmd == *git* && ( $cmd == *add* || $cmd == *commit* ) ]] || exit 0
  local reason rc=0
  if command -v python3 >/dev/null 2>&1; then
    reason=$(printf '%s' "$cmd" | python3 "$_GITADD_PY" gitadd 2>/dev/null) || rc=$?
  else
    rc=127
  fi
  if [ $rc -ne 0 ]; then
    reason="cannot parse the command (python3 or shell_cmd.py unavailable)"
  elif [ -z "$reason" ]; then
    exit 0
  fi
  jq -n --arg r "git add guard: $reason" '{
    "hookSpecificOutput": {
      "hookEventName": "PreToolUse",
      "permissionDecision": "deny",
      "permissionDecisionReason": $r
    }
  }'
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  command -v jq >/dev/null 2>&1 || exit 0
  input=$(cat)
  cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)
  [ -z "$cmd" ] && exit 0
  cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
  guard_git_add
fi
