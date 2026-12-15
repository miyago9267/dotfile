#!/usr/bin/env bash
# PreToolUse(Bash) dispatcher：一個 bash process 依序跑九個 guard，取代六個獨立 hook（slack-zh 為新增）。
# 每個 guard 是各自檔案裡的函式（檔案單獨執行時行為不變），在 subshell 內執行（fork，不另開 bash）。
# 原本六個 hook 平行執行、由 Claude 合併結果；這裡用同樣的優先序：
#   deny > allow（任何 guard 都不回 ask，SPEC R35）；同級取檔案順序第一個（auto-yes, git-add, commit-attribution, ops-write, destructive, secret, slack-zh, release, cmd-rules）。
#   auto-yes 的 updatedInput 與 ops-write 的 systemMessage 與決定無關，會併入最後輸出。
set -u
if ! command -v jq >/dev/null 2>&1; then
  # 沒有 jq 就無法判斷任何指令，fail closed；不能呼叫外部指令，JSON 用 printf 手寫
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"pre-bash guard: 找不到 jq，無法檢查指令，一律擋下。請先安裝 jq 或修好 PATH"}}'
  exit 0
fi
D=${BASH_SOURCE[0]}; case $D in */*) D=${D%/*} ;; *) D=. ;; esac
input=$(cat)
eval "$(printf '%s' "$input" | jq -r '"cmd=\(.tool_input.command // "" | @sh)\ncwd=\(.cwd // "" | @sh)"' 2>/dev/null)"
cmd=${cmd-}; cwd=${cwd-}
while [[ $cmd == *$'\n' ]]; do cmd=${cmd%$'\n'}; done
[ -z "$cmd" ] && exit 0
# 整體保險：hook 逾時等於放行（SPEC R6），所以自己限時，逾時改 deny。
# 外層用 timeout 重跑自己（PRE_BASH_INNER 標記內層）；沒有 timeout / gtimeout 時略過這層。
if [ -z "${PRE_BASH_INNER:-}" ]; then
  _to=$(command -v timeout || command -v gtimeout) || _to=""
  if [ -n "$_to" ]; then
    out=$(printf '%s' "$input" | PRE_BASH_INNER=1 "$_to" "${PRE_BASH_TIMEOUT:-7}" bash "${BASH_SOURCE[0]}"); rc=$?
    if [ $rc -eq 124 ]; then
      printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"pre-bash guard: 檢查指令耗時過長（指令過長或過於複雜），hook 逾時等於放行所以改為擋下。請把指令拆成較短的指令再執行"}}'
    else
      [ -n "$out" ] && printf '%s\n' "$out"
    fi
    exit 0
  fi
fi
INPUT=$input CMD=$cmd

. "$D/auto-yes.sh"
. "$D/git-add-guard.sh"
. "$D/commit-attribution-guard.sh"
. "$D/ops-write-guard.sh"
. "$D/destructive-guard.sh"
. "$D/secret-guard.sh"
. "$D/slack-zh-guard.sh"
. "$D/release-guard.sh"
. "$D/cmd-rules-guard.sh"

deny="" allow="" upd="" msgs=""
collect() { # output
  local o=$1
  [ -z "$o" ] && return 0
  case "$o" in
    *'"permissionDecision": "deny"'*) [ -z "$deny" ] && deny=$o ;;
    *'"permissionDecision": "allow"'*) [ -z "$allow" ] && allow=$o
      case "$o" in *'"updatedInput"'*) [ -z "$upd" ] && upd=$o ;; esac ;;
    *) msgs=$o ;;   # 只有 systemMessage
  esac
}
collect "$(guard_auto_yes)"
collect "$(guard_git_add)"
collect "$(guard_commit_attribution)"
collect "$(guard_ops_write)"
collect "$(guard_destructive)"
collect "$(guard_secret)"
collect "$(guard_slack_zh)"
collect "$(guard_release)"
collect "$(guard_cmd_rules)"

win=${deny:-$allow}
if [ -z "$win" ]; then
  [ -n "$msgs" ] && printf '%s\n' "$msgs"
  exit 0
fi
# 沒有要併入的東西時原樣輸出
if [ -z "$msgs" ] && { [ -z "$upd" ] || [ "$win" = "$upd" ] || [ -n "$deny" ]; }; then
  printf '%s\n' "$win"
  exit 0
fi
extra='{}'
[ -n "$msgs" ] && extra=$(printf '%s' "$msgs")
if [ -n "$upd" ] && [ "$win" != "$upd" ] && [ -z "$deny" ]; then
  jq -n --argjson w "$win" --argjson m "$extra" --argjson u "$upd" \
    '$w + $m | .hookSpecificOutput.updatedInput = $u.hookSpecificOutput.updatedInput'
else
  jq -n --argjson w "$win" --argjson m "$extra" '$w + $m'
fi
exit 0
