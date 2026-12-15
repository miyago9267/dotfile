#!/usr/bin/env bash

# 回傳 0 表示某段 git add / git commit 的路徑參數指到 .ai/（commit 先去掉引號內的訊息再看）
git_stages_ai_dir() {
  local seg verb rest t re='[[:space:]]git([[:space:]]+(-C|-c)[[:space:]]+[^[:space:]]+)*[[:space:]]+(add|commit)([[:space:]]|$)'
  set -f
  while IFS= read -r seg; do
    seg=" $seg"
    [[ $seg =~ $re ]] || continue
    verb=${BASH_REMATCH[3]}
    rest=${seg#*"${BASH_REMATCH[0]}"}
    if [ "$verb" = commit ]; then
      rest=$(printf '%s' "$rest" | sed -E "s/\"[^\"]*\"//g; s/'[^']*'//g")
    fi
    for t in $rest; do
      t=${t//[\"\']/}
      [[ $t =~ (^|/)\.ai(/|$) ]] && return 0
    done
  done < <(printf '%s\n' "$cmd" | tr ';&|' '\n\n\n')
  return 1
}

guard_git_add() {
  set -uo pipefail
  [[ $cmd =~ git([[:space:]]+(-C|-c)[[:space:]]+[^[:space:]]+)*[[:space:]]+(add|commit) ]] || exit 0
  local reason
  if printf '%s\n' "$cmd" | grep -Eq '(^|[;&|[:space:]])git[[:space:]]+add([[:space:]]+--)?[[:space:]]+(\.|-A)([[:space:];&|]|$)'; then
    reason="use explicit paths instead of git add . or git add -A"
  elif git_stages_ai_dir; then
    reason=".ai/ is gitignored session state and must not be staged or committed"
  else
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
