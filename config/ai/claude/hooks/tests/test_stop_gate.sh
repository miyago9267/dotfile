#!/usr/bin/env bash
# stop-gate.py 的測試：R7 統一關卡、R8 每回合預算、R22/R23/R31 交棒偵測。資料一律在 mktemp 目錄。
set -u
HOOKS="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$HOOKS/stop-gate.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME"
export BASH_WRITE_STATE="$T/bw"
fail=0

# mk <檔名> <user uuid> <user 文字> [edit|deny|ask]...：產生一個回合的 transcript
mk() {
  python3 - "$T/$1" "$2" "$3" "${@:4}" <<'PY'
import json, sys
path, uid, prompt, *kinds = sys.argv[1:]
rows = [{"type": "user", "uuid": uid, "message": {"role": "user", "content": prompt}}]
def tool(name, inp, result=None, err=False):
    rows.append({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": f"t{len(rows)}", "name": name, "input": inp}]}})
    if result is not None:
        rows.append({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": f"t{len(rows)-1}", "content": result, "is_error": err}]}})
for k in kinds:
    if k == "edit": tool("Edit", {"file_path": "/x/foo.py"}, "ok")
    if k == "deny": tool("Bash", {"command": "git add ."}, "PreToolUse:Bash hook error: git add guard: use explicit paths", True)
    if k == "ask": tool("AskUserQuestion", {"questions": []}, "ok")
open(path, "w").write("\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")
PY
}

# run <transcript> <訊息> <active 0|1> [event] [session]：stdout 為 hook 輸出
run() {
  python3 -c 'import json,sys; print(json.dumps({"transcript_path":sys.argv[1],"session_id":sys.argv[5],"hook_event_name":sys.argv[4],"last_assistant_message":sys.argv[2],"stop_hook_active":sys.argv[3]=="1","agent_id":"a1"},ensure_ascii=False))' \
    "$T/$1" "$2" "$3" "${4:-Stop}" "${5:-s0}" | python3 "$HOOK" 2>"$T/err"
}
expect_block() { # 名稱 輸出 [必含字串...]
  local n=$1 out=$2; shift 2
  printf '%s' "$out" | grep -q '"decision": *"block"' || { echo "FAIL $n：應該擋 -> $out"; fail=1; return; }
  for s in "$@"; do printf '%s' "$out" | grep -q -- "$s" || { echo "FAIL $n：reason 缺少 $s -> $out"; fail=1; }; done
}
expect_pass() { [ -z "$2" ] || { echo "FAIL $1：應該放行 -> $2"; fail=1; }; }

ENG="Here is a long English paragraph describing what was done today in detail."

# --- R8：同時違反 completion、zh-tw、交棒 ---
mk r8.jsonl u1 "改一下 foo" edit
M="$ENG

要我直接推送嗎？"
o=$(run r8.jsonl "$M" 0 Stop r8); expect_block r8_first "$o" "沒有驗證" "繁體中文" "推薦做法" "3 項"
o=$(run r8.jsonl "$M" 1 Stop r8); expect_block r8_retry_lang_only "$o" "繁體中文"
printf '%s' "$o" | grep -q "沒有驗證" && { echo "FAIL r8_retry：不該再列 completion"; fail=1; }
o=$(run r8.jsonl "$M" 1 Stop r8); expect_pass r8_third "$o"
o=$(run r8.jsonl "$M" 0 Stop r8); expect_pass r8_cap_even_if_not_active "$o"
# 重試後語言已修好：放行
mk r8b.jsonl u2 "改一下 foo" edit
o=$(run r8b.jsonl "$M" 0 Stop r8b); expect_block r8b_first "$o"
o=$(run r8b.jsonl "已改好，驗證另補。" 1 Stop r8b); expect_pass r8b_fixed "$o"
# 重試時上一輪沒有語言問題：放行
mk r8c.jsonl u3 "改一下 foo" edit
o=$(run r8c.jsonl "已改好。" 0 Stop r8c); expect_block r8c_first "$o" "沒有驗證"
o=$(run r8c.jsonl "已改好。" 1 Stop r8c); expect_pass r8c_retry_no_lang "$o"
# 新回合重置計數
mk r8.jsonl u9 "再改一次" edit
o=$(run r8.jsonl "已改好。" 0 Stop r8); expect_block r8_new_turn "$o" "沒有驗證"
# 單一違規時 reason 不加編號標頭
printf '%s' "$o" | grep -q "項要一次處理" && { echo "FAIL single_header"; fail=1; }
# stop-gate 狀態檔存在
[ -f "$HOME/.claude/state/stop-gate/r8.json" ] || { echo "FAIL state_file"; fail=1; }

# --- R22 / R23 ---
mk plain.jsonl p1 "做 X"
o=$(run plain.jsonl "改好了，測試都過。要我直接推送嗎？" 0 Stop p1); expect_block r22_want_me "$o" "推薦做法" "假設"
o=$(run plain.jsonl "改好了。要不要我順便補測試？" 0 Stop p2); expect_block r22_yaobuyao "$o"
o=$(run plain.jsonl "改好了。要的話我可以再補一份文件。" 0 Stop p3); expect_block r22_ifyouwant "$o"
o=$(run plain.jsonl "改好了。需要我把它合進 main 嗎？" 0 Stop p4); expect_block r22_need_me "$o"
o=$(run plain.jsonl "Done. Shall I push it now?" 0 Stop p5); expect_block r22_shall_i "$o"
o=$(run plain.jsonl "做完了。有兩條路：
1. 先合併
2. 先觀察
你選哪個？" 0 Stop p6); expect_block r22_option_list "$o"
o=$(run plain.jsonl "改了這些：

1. 修 A
2. 修 B" 0 Stop p7); expect_pass r22_report_list "$o"
o=$(run plain.jsonl "阻塞：要不要 force push 由你決定？" 0 Stop p8); expect_pass r23_blocked_gated "$o"
o=$(run plain.jsonl "阻塞：測試環境起不來，缺少依賴套件。要我重試嗎？" 0 Stop p9); expect_block r23_blocked_not_gated "$o"
mk ask.jsonl p2 "做 X" ask
o=$(run ask.jsonl "要我直接推送嗎？" 0 Stop p10); expect_pass r23_ask_user_question "$o"
mk opt.jsonl p3 "先給我方案，先別做"
o=$(run opt.jsonl "要我直接推送嗎？" 0 Stop p11); expect_pass r23_user_wants_options "$o"
o=$(run plain.jsonl "環境建好了，你跑完跟我說一聲。" 0 Stop p12); expect_pass r23_wait_for_user "$o"
o=$(run plain.jsonl "改好了。你跑完那個腳本之後，要我接著看 log 的話跟我說一聲。" 0 Stop p13); expect_pass r23_wait_for_user_sentence "$o"
o=$(run plain.jsonl "改好了。
> 要我直接推送嗎？" 0 Stop p14); expect_pass r22_in_quote "$o"
o=$(run plain.jsonl '改好了。
```
要我直接推送嗎？
```' 0 Stop p15); expect_pass r22_in_code "$o"
o=$(run plain.jsonl "你問要不要我推送嗎？我先推了。已完成，測試全過，結果如上。" 0 Stop p16); expect_pass r22_midtext "$o"

# --- R31 ---
mk deny.jsonl d1 "做 X" deny
o=$(run plain.jsonl "改好了，要不要一起提交推送。" 0 Stop d2); expect_pass r31_no_deny "$o"
o=$(run deny.jsonl "改好了，要不要一起提交推送。" 0 Stop d3); expect_block r31_after_deny "$o"

# --- SubagentStop 只查語言 ---
o=$(run plain.jsonl "要我直接推送嗎？" 0 SubagentStop s1); expect_pass sub_no_handoff "$o"
o=$(run plain.jsonl "这个问题已经处理好了，请在设置里确认配置。" 0 SubagentStop s2); expect_block sub_simplified "$o" "簡體"
o=$(run plain.jsonl "这个问题已经处理好了，请在设置里确认配置。" 1 SubagentStop s2); expect_block sub_retry_lang "$o" "簡體"

# --- /goal 期間只報 goal，不重複報 R22 ---
printf '%s\n' '{"type":"user","uuid":"g1","message":{"role":"user","content":"<command-name>/goal</command-name>\n<command-args>直接做到底</command-args>"}}' > "$T/goal.jsonl"
o=$(run goal.jsonl "要我繼續嗎？" 0 Stop g2)
expect_block goal_only "$o" "/goal 還在生效"
printf '%s' "$o" | grep -q "推薦做法" && { echo "FAIL goal_dup_r22"; fail=1; }

# --- R5：阻塞＋原因放行 completion（language 仍檢查）---
mk blk.jsonl b1 "改 foo" edit
o=$(run blk.jsonl "阻塞：測試環境起不來，缺少依賴套件。" 0 Stop b2); expect_pass r5_blocked "$o"

# --- dispatcher 例外：不擋並寫 log ---
rm -f "$HOME/.claude/state/stop-gate/errors.log"
o=$(printf '%s' '{"hook_event_name":"Stop","last_assistant_message":5,"session_id":"e1"}' | python3 "$HOOK" 2>/dev/null)
expect_pass dispatcher_exception "$o"
grep -q "TypeError" "$HOME/.claude/state/stop-gate/errors.log" 2>/dev/null || { echo "FAIL errors_log"; fail=1; }
o=$(printf 'not json' | python3 "$HOOK" 2>/dev/null); expect_pass bad_json "$o"

# --- 單一 check 例外：算未通過並註明 ---
cp "$HOOKS/stop-gate.py" "$HOOKS/completion-evidence-guard.py" "$HOOKS/zh-tw-guard.py" "$T/"
printf 'import sys\nsys.exit(1)\n' > "$T/goal-handoff-guard.py"
o=$(python3 -c 'import json; print(json.dumps({"transcript_path":"'"$T"'/plain.jsonl","session_id":"c1","hook_event_name":"Stop","last_assistant_message":"已完成。"}))' | python3 "$T/stop-gate.py" 2>/dev/null)
expect_block check_exception "$o" "goal-handoff-guard.py" "例外"

[ $fail = 0 ] && echo "all passed"; exit $fail
