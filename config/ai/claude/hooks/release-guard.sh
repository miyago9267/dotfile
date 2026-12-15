#!/usr/bin/env bash
# 發版類指令（gh release create、npm|pnpm|bun|cargo publish、twine upload、git push --tags）一律 deny。
# 規格原本寫 ask，但 bypassPermissions 下 ask 會被略過（Claude Code 2.1.281 實測），所以用 deny，
# 訊息要求使用者自己執行或明確授權。先去掉 heredoc 內文與引號內文字，避免訊息或文件提到指令就被擋。

guard_release() {
  set -uo pipefail
  [[ $cmd == *release* || $cmd == *publish* || $cmd == *twine* || $cmd == *--tags* ]] || exit 0
  local flat
  flat=$(printf '%s\n' "$cmd" | awk '
    skip != "" { t = $0; sub(/^[ \t]+/, "", t); if (t == skip || $0 == skip) skip = ""; next }
    {
      print
      if (match($0, /<<-?[ \t]*["\x27]?[A-Za-z_][A-Za-z_0-9]*/)) {
        d = substr($0, RSTART, RLENGTH); sub(/^<<-?[ \t]*["\x27]?/, "", d); skip = d
      }
    }' | tr '\n' ';' | sed -E "s/\"[^\"]*\"//g; s/'[^']*'//g")
  local b='(^|[;&|(])[[:space:]]*'
  local g='git([[:space:]]+(-C|-c)[[:space:]]+[^[:space:]]+)*'
  if printf '%s\n' "$flat" | grep -Eq "${b}(gh[[:space:]]+release[[:space:]]+create|(npm|pnpm|bun|cargo)[[:space:]]+publish|twine[[:space:]]+upload)([[:space:]]|;|\$)" \
    || printf '%s\n' "$flat" | grep -Eq "${b}${g}[[:space:]]+push([[:space:]][^;&|]*)?[[:space:]]--tags([[:space:]]|;|\$)"; then
    jq -n '{
      "hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": "release guard: 發版指令（release / publish / push --tags）不由 agent 執行。請使用者自己執行，或由使用者明確授權後再做"
      }
    }'
  fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  command -v jq >/dev/null 2>&1 || exit 0
  input=$(cat)
  cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)
  [ -z "$cmd" ] && exit 0
  guard_release
fi
