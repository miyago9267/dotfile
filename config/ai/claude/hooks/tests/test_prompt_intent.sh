#!/usr/bin/env bash
# prompt-submit.sh 的 state_intent 測試：首個 prompt / HEAVY 觸發、TRIVIAL 抑制、slash 與空 prompt 不提醒，
# 以及與 session_sync 輸出合併成同一份合法 JSON。HOME 全指到 mktemp 目錄，不碰真實 ~/.cache 與記憶目錄。
set -u
D=$(cd "$(dirname "$0")/.." && pwd)
PS="$D/prompt-submit.sh"
command -v jq >/dev/null 2>&1 || { echo "FAIL 需要 jq"; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; unset SHOAL_JEV_MODE; unset CLAUDE_CODE_ENTRYPOINT
S="$HOME/.cache/agent-sessions"
SHARED="$HOME/.claude/memories"
mkdir -p "$SHARED" "$T/proj/memory" "$T/repo/.git"
fail=0
ok() { [ "$2" = 1 ] || { echo "FAIL $1"; fail=1; }; }
ctx() { jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null; }
prompt() { # sid text
  jq -n --arg s "$1" --arg p "$2" --arg c "$T/repo" --arg t "$T/proj/x.jsonl" \
    '{session_id:$s,prompt:$p,cwd:$c,transcript_path:$t}' | bash "$PS" 2>/dev/null
}
has() { printf '%s' "$2" | grep -qF -- "$3"; }
REMIND="Miyago 的提示通常很短"

# 1. 首個短 prompt：有提醒，輸出為合法 JSON 且不含 INTERNALLY
out=$(prompt I1 "hello")
has "" "$out" "$REMIND" && ok first_short_remind 1 || ok first_short_remind 0
printf '%s' "$out" | jq -e . >/dev/null 2>&1; ok valid_json "$([ $? = 0 ] && echo 1)"
has "" "$out" "INTERNALLY" && ok no_internally 0

# 2. 同一 sid 第二個普通短 prompt：沒有提醒
out=$(prompt I1 "hi again")
has "" "$out" "$REMIND" && ok second_plain_silent 0 || ok second_plain_silent 1

# 3. 同一 sid 第二個 prompt 命中 HEAVY：有提醒
out=$(prompt I1 "幫我重構這個模組")
has "" "$out" "$REMIND" && ok second_heavy_remind 1 || ok second_heavy_remind 0

# 4. 首個 prompt 是 TRIVIAL 短句：沒有提醒
out=$(prompt I2 "幫我修錯字")
has "" "$out" "$REMIND" && ok first_trivial_silent 0 || ok first_trivial_silent 1

# 5. 首個 prompt 是 slash command：沒有提醒
out=$(prompt I3 "/clear")
has "" "$out" "$REMIND" && ok first_slash_silent 0 || ok first_slash_silent 1

# 6. 首個 prompt 是 // 跳脫：沒有提醒
out=$(prompt I4 "//hello")
has "" "$out" "$REMIND" && ok first_double_slash_silent 0 || ok first_double_slash_silent 1

# 7. 空 prompt：沒有提醒
out=$(prompt I5 "")
has "" "$out" "$REMIND" && ok empty_silent 0 || ok empty_silent 1

# 8. sid 格式不符或缺少：不算第一個，只看 HEAVY
out=$(prompt "bad sid!" "hello")
has "" "$out" "$REMIND" && ok bad_sid_not_first 0 || ok bad_sid_not_first 1
out=$(prompt "" "hello")
has "" "$out" "$REMIND" && ok empty_sid_not_first 0 || ok empty_sid_not_first 1

# 9. 非 JSON 輸入：不算第一個，只看 HEAVY
out=$(printf 'hello' | bash "$PS" 2>/dev/null)
has "" "$out" "$REMIND" && ok plain_not_first 0 || ok plain_not_first 1
out=$(printf '幫我重構這個模組' | bash "$PS" 2>/dev/null)
has "" "$out" "$REMIND" && ok plain_heavy_remind 1 || ok plain_heavy_remind 0

# 10. 首個 prompt 的提醒與 session_sync 輸出同時出現在同一份合法 JSON
prompt I6 "hello" >/dev/null
touch -t 202001010000 "$S/I6.memstamp"
echo "intent-note" >"$SHARED/intent-note.md"
out=$(prompt I6 "幫我重構這個模組")
printf '%s' "$out" | jq -e . >/dev/null 2>&1; ok combo_valid_json "$([ $? = 0 ] && echo 1)"
has "" "$out" "$REMIND" && ok combo_has_remind 1 || ok combo_has_remind 0
has "" "$out" "其他 session 更新了記憶" && ok combo_has_sync 1 || ok combo_has_sync 0

# 11. 非互動執行（CLAUDE_CODE_ENTRYPOINT=sdk-cli，claude -p）：首個與 HEAVY prompt 都不提醒
out=$(CLAUDE_CODE_ENTRYPOINT=sdk-cli prompt S1 "hello")
has "" "$out" "$REMIND" && ok sdk_first_silent 0 || ok sdk_first_silent 1
out=$(CLAUDE_CODE_ENTRYPOINT=sdk-cli prompt S1 "幫我重構這個模組")
has "" "$out" "$REMIND" && ok sdk_heavy_silent 0 || ok sdk_heavy_silent 1

# 12. 互動 CLI（CLAUDE_CODE_ENTRYPOINT=cli）：首個 prompt 有提醒
out=$(CLAUDE_CODE_ENTRYPOINT=cli prompt C1 "hello")
has "" "$out" "$REMIND" && ok cli_first_remind 1 || ok cli_first_remind 0

[ $fail = 0 ] && echo "all passed"; exit $fail
