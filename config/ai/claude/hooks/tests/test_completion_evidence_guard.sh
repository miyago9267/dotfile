#!/usr/bin/env bash
# completion-evidence-guard.py 的回歸測試：本回合改了程式檔、之後沒有驗證就停 → exit 2，其他情況放行。
set -u
HOOK="$(cd "$(dirname "$0")/.." && pwd)/completion-evidence-guard.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export DISPATCH_STATE="$T/ds" BASH_WRITE_STATE="$T/bw"; mkdir -p "$DISPATCH_STATE" "$BASH_WRITE_STATE"
fail=0

# transcript 由簡寫產生：U=真 user 訊息、R=tool_result、E:path=Edit、W:path=Write、B:cmd=Bash、A:type=Agent、N:描述[|result|task-id|cwd]=背景 Agent 完成通知（真 user 訊息）、F:cmd=失敗的 Bash（is_error）、Q:同 N 但為附件式通知（attachment queued_command）、L:type=背景啟動的 Agent（tool_result 是 Async agent launched，agentId 為 aL）
mk() { # 檔名 步驟...
  out="$T/$1.jsonl"; shift
  python3 - "$out" "$@" <<'PY'
import json, sys
out, steps = sys.argv[1], sys.argv[2:]
rows = []
for i, s in enumerate(steps):
    k, _, v = s.partition(":")
    if k == "U":
        rows.append({"type": "user", "message": {"role": "user", "content": v or "請做事"}})
    elif k in "NQ":
        d, res, tid, cwd = (v.split("|") + ["done", "a1", ""])[:4] if "|" in v else (v, "done", "a1", "")
        text = (f"<task-notification>\n<task-id>{tid}</task-id>\n<tool-use-id>tN</tool-use-id>\n<status>completed</status>\n<summary>Agent \"{d}\" finished</summary>\n<result>{res}</result>\n</task-notification>")
        rows.append({"type": "user", "cwd": cwd, "message": {"role": "user", "content": text}} if k == "N" else
                    {"type": "attachment", "cwd": cwd, "attachment": {"type": "queued_command", "prompt": text, "commandMode": "task-notification"}})
    elif k == "L":
        rows.append({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": f"t{i}", "name": "Agent", "input": {"subagent_type": v, "prompt": "x", "run_in_background": True}}]}})
        rows.append({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": f"t{i}", "content": [{"type": "text", "text": "Async agent launched successfully.\nagentId: aL (internal ID)\nThe agent is working in the background."}]}]}})
    elif k == "R":
        rows.append({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": f"t{i}", "content": "ok"}]}})
    else:
        name, inp = {
            "E": ("Edit", {"file_path": v}), "W": ("Write", {"file_path": v}),
            "M": ("MultiEdit", {"file_path": v}), "B": ("Bash", {"command": v}),
            "A": ("Agent", {"subagent_type": v, "prompt": "x"}), "F": ("Bash", {"command": v}),
        }[k]
        rows.append({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": f"t{i}", "name": name, "input": inp}]}})
        rows.append({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": f"t{i}", "content": "ok", "is_error": k == "F"}]}})
open(out, "w").write("\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n")
PY
}

run() { # name expect(block|pass) transcript message [reentry]
  json=$(python3 -c 'import json,sys; print(json.dumps({"transcript_path":sys.argv[1],"last_assistant_message":sys.argv[2],"stop_hook_active":sys.argv[3]=="1"},ensure_ascii=False))' "$T/$3" "$4" "${5:-0}")
  err=$(printf '%s' "$json" | python3 "$HOOK" 2>&1 >/dev/null); rc=$?
  if [ "$2" = block ]; then { [ $rc = 2 ] && echo "$err" | grep -q '阻塞：'; } || { echo "FAIL $1 rc=$rc"; fail=1; }
  else [ $rc = 0 ] && [ -z "$err" ] || { echo "FAIL $1 rc=$rc: $err"; fail=1; }; fi
}

DONE="已完成。"
# 紅案例
mk edit_sh U "E:/r/a.sh"
run edit_sh_no_verify block edit_sh.jsonl "$DONE"
mk edit_then_verify_then_edit U "E:/r/a.sh" "B:bash tests/test_a.sh" "E:/r/b.py"
run edit_after_verify block edit_then_verify_then_edit.jsonl "$DONE"
mk write_no_verify U "W:/r/x.ts"
run write_ts_no_verify block write_no_verify.jsonl "$DONE"
mk multiedit U "M:/r/x.go"
run multiedit_no_verify block multiedit.jsonl "$DONE"
mk agent_writer U "A:shoal:executor"
run writer_agent_no_verify block agent_writer.jsonl "$DONE"
mk md_plus_sh U "E:/r/a.md" "E:/r/a.sh"
run md_and_sh_no_verify block md_plus_sh.jsonl "$DONE"
mk lint_only_before U "B:shellcheck a.sh" "E:/r/a.sh"
run verify_before_edit block lint_only_before.jsonl "$DONE"
mk blocked_not_first_line U "E:/r/a.sh"
run blocked_not_first_line block blocked_not_first_line.jsonl "改好了。
阻塞：沒有環境"
mk old_turn_verify U "B:bash tests/test_a.sh" "E:/r/a.sh" "R:" "U:再改一下" "E:/r/b.sh"
run new_turn_edit_only block old_turn_verify.jsonl "$DONE"

mk notify_writer U "R:" "N:[fast:m] feat: 改東西"
run writer_notification_no_verify block notify_writer.jsonl "$DONE"

# 綠案例
mk notify_verified U "N:[complex:m] fix: x" "B:bash config/ai/claude/hooks/tests/run-all.sh"
run writer_notification_then_verify pass notify_verified.jsonl "$DONE"
mk notify_readonly U "N:研究 hook 行為"
run readonly_agent_notification pass notify_readonly.jsonl "$DONE"
mk edit_verify U "E:/r/a.sh" "B:bash config/ai/claude/hooks/tests/run-all.sh"
run edit_then_tests pass edit_verify.jsonl "$DONE"
mk only_md U "E:/r/a.md" "W:/r/b.txt"
run only_md_txt pass only_md.jsonl "$DONE"
run reentry pass edit_sh.jsonl "$DONE" 1
run blocked_prefix pass edit_sh.jsonl "阻塞：沒有可跑的測試環境，只能手動驗證。"
run blocked_bold pass edit_sh.jsonl "**阻塞：** 缺憑證，無法登入。"
run blocked_reason_too_short block edit_sh.jsonl "阻塞：缺憑證"
run blocked_empty_reason block edit_sh.jsonl "阻塞："
mk verifier_agent U "E:/r/a.sh" "A:shoal:verifier"
run verifier_after_edit pass verifier_agent.jsonl "$DONE"
mk watcher_agent U "W:/r/a.py" "A:shoal:watcher"
run watcher_after_edit pass watcher_agent.jsonl "$DONE"
mk no_edit U "B:ls" "A:shoal:scout"
run no_edit pass no_edit.jsonl "$DONE"
mk readonly_agent_md U "E:/r/a.md" "A:shoal:scout"
run md_with_readonly_agent pass readonly_agent_md.jsonl "$DONE"
mk new_turn_clean U "E:/r/a.sh" "R:" "U:現在只問問題"
run new_turn_after_edit pass new_turn_clean.jsonl "$DONE"
for c in "pytest -q" "go test ./..." "bun test" "npm test" "npx tsc --noEmit" "jq -e . x.json" "python3 rules_audit.py" "bash mutation_gate.sh" "cd d && bash -n a.sh && shellcheck a.sh"; do
  mk "v$$" U "E:/r/a.sh" "B:$c"
  run "verify_cmd[$c]" pass "v$$.jsonl" "$DONE"
done
for c in "FOO=1 pytest -q" "cd d && bash tests/run-all.sh >/dev/null 2>&1"; do
  mk "v$$" U "E:/r/a.sh" "B:$c"
  run "verify_cmd[$c]" pass "v$$.jsonl" "$DONE"
done
for c in "echo pytest" "git commit -m 'run pytest'" $'python3 - <<\'EOF\'\nbash tests/run-all.sh\nEOF'; do
  mk "m$$" U "E:/r/a.sh" "B:$c"
  run "mention_not_verify[${c%%$'\n'*}]" block "m$$.jsonl" "$DONE"
done
mk benign U "E:/r/a.sh" "B:git status"
run git_status_is_not_verify block benign.jsonl "$DONE"

# 背景 Agent：啟動不算改檔；完成通知依 child 摘要或宣稱加 live tree 判斷
mk bg_launch U "L:shoal:executor"
run bg_launch_not_edit pass bg_launch.jsonl "$DONE"
mk bg_launch_applier U "L:shoal:applier" "E:/r/a.sh"
run bg_launch_plus_real_edit block bg_launch_applier.jsonl "$DONE"
mk fg_agent U "A:shoal:applier"
run foreground_agent_unchanged block fg_agent.jsonl "$DONE"
sumstate() { # session task-id wrote(JSON list) verified(True|False)
  python3 -c 'import json,sys; json.dump({"records":[],"done":{sys.argv[2]:{"wrote":json.loads(sys.argv[3]),"verified":sys.argv[4]=="True","tool_use_id":""}}}, open(sys.argv[5],"w"))' "$1" "$2" "$3" "$4" "$DISPATCH_STATE/$1.json"
}
mk bg_done_verified N:"[fast:m] fix: x||ax"; sumstate bg_done_verified ax '["/r/a.sh"]' True
run notify_child_verified pass bg_done_verified.jsonl "$DONE"
mk bg_done_unverified N:"[fast:m] fix: x||ay"; sumstate bg_done_unverified ay '["/r/a.sh","/r/b.sh"]' False
run notify_child_unverified block bg_done_unverified.jsonl "$DONE"
grep -q 'a.sh' < <(printf '{"transcript_path":"%s","last_assistant_message":"x"}' "$T/bg_done_unverified.jsonl" | python3 "$HOOK" 2>&1) || { echo "FAIL notify_child_unverified_names_files"; fail=1; }
mk bg_done_nowrite N:"[fast:m] study||az"; sumstate bg_done_nowrite az '[]' True
run notify_child_no_write pass bg_done_nowrite.jsonl "$DONE"
# 找不到摘要：宣稱已推送且 live tree 乾淨才放行
R="$T/repo"; git init -q "$R" && git -C "$R" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
PUSHED="已提交並推送 $R: abc1234..def5678  main -> main"
mk nosum_clean N:"[fast:m] fix: x|$PUSHED|nx|"
run notify_no_summary_pushed_clean pass nosum_clean.jsonl "$DONE"
echo dirty > "$R/f.txt"
run notify_no_summary_pushed_dirty block nosum_clean.jsonl "$DONE"
rm "$R/f.txt"
mk nosum_noclaim N:"[fast:m] fix: x|做完了 $R|nx|"
run notify_no_summary_no_claim block nosum_noclaim.jsonl "$DONE"
mk nosum_tests N:"[fast:m] fix: x|run-all 全過 $R|nx|"
run notify_no_summary_tests_pass_clean pass nosum_tests.jsonl "$DONE"
mk nosum_norepo N:"[fast:m] fix: x|已推送 abc1234..def5678 main -> main|nx|"
run notify_no_summary_no_repo block nosum_norepo.jsonl "$DONE"

# 驗證失敗不算驗證
says() { # name transcript 有(1)|沒有(0) 字串
  printf '{"transcript_path":"%s","last_assistant_message":"x"}' "$T/$2" | python3 "$HOOK" 2>&1 | grep -q "$4"
  [ $? = $((1 - $3)) ] || { echo "FAIL $1"; fail=1; }
}
mk vfail U "E:/r/a.sh" "F:bash tests/test_a.sh"
says failed_verify_message vfail.jsonl 1 '改檔後的驗證沒有成功（失敗或被擋下）'
[ "$(printf '{"transcript_path":"%s"}' "$T/vfail.jsonl" | python3 "$HOOK" >/dev/null 2>&1; echo $?)" = 2 ] || { echo "FAIL failed_verify_block"; fail=1; }
run failed_verify_reentry pass vfail.jsonl "$DONE" 1
mk vfail_ok U "E:/r/a.sh" "F:bash tests/test_a.sh" "B:bash tests/test_a.sh"
run failed_then_rerun_ok pass vfail_ok.jsonl "$DONE"
mk vfail_old U "E:/r/a.sh" "F:bash tests/test_a.sh" "E:/r/a.sh"
run edit_after_failed_verify block vfail_old.jsonl "$DONE"
says edit_after_failed_verify_message vfail_old.jsonl 0 '驗證沒有成功'

# 附件式完成通知：同一套判斷，不重設回合，同一通知只計一次
mk att_unver U "Q:[fast:m] fix: x||ay"; cp "$DISPATCH_STATE/bg_done_unverified.json" "$DISPATCH_STATE/att_unver.json"
run attachment_unverified block att_unver.jsonl "$DONE"
mk att_ver U "Q:[fast:m] fix: x||ax"; sumstate att_ver ax '["/r/a.sh"]' True
run attachment_verified pass att_ver.jsonl "$DONE"
mk att_ver_main U "E:/r/m.sh" "Q:[fast:m] fix: x||ax"; sumstate att_ver_main ax '["/r/a.sh"]' True
run attachment_verified_keeps_main_edit block att_ver_main.jsonl "$DONE"
mk att_claim_main U "E:/r/m.sh" "Q:[fast:m] fix: x|$PUSHED|nx|"
run attachment_claim_clean_keeps_main_edit block att_claim_main.jsonl "$DONE"
mk att_dup U "Q:[fast:m] fix: x||ay" "B:bash tests/test_a.sh" "N:[fast:m] fix: x||ay"; sumstate att_dup ay '["/r/a.sh"]' False
run attachment_then_user_dup_counted_once pass att_dup.jsonl "$DONE"
mk att_dup_edit U "E:/r/m.sh" "Q:[fast:m] fix: x||ax" "N:[fast:m] fix: x||ax"; sumstate att_dup_edit ax '["/r/a.sh"]' True
run user_dup_does_not_reset_turn block att_dup_edit.jsonl "$DONE"
mk att_resumed U "Q:[fast:m] fix: x|第一次|ay|" "B:bash tests/test_a.sh" "Q:[fast:m] fix: x|續跑又改|ay|"; sumstate att_resumed ay '["/r/a.sh"]' False
run resumed_agent_second_notification_counts block att_resumed.jsonl "$DONE"
mk bg_verifier U "E:/r/a.sh" "L:shoal:verifier"
run background_verifier_launched pass bg_verifier.jsonl "$DONE"

printf 'not json' | python3 "$HOOK" >/dev/null 2>&1 || { echo "FAIL bad_json"; fail=1; }
# R3：讀不到 transcript 擋一次，重試（stop_hook_active）放行
inv() { # transcript路徑 訊息 re-entry(0|1) → exit code
  python3 -c 'import json,sys; print(json.dumps({"transcript_path":sys.argv[1],"last_assistant_message":sys.argv[2],"stop_hook_active":sys.argv[3]=="1"},ensure_ascii=False))' "$1" "$2" "$3" | python3 "$HOOK" >/dev/null 2>&1; echo $?
}
[ "$(printf '{"stop_hook_active":false}' | python3 "$HOOK" >/dev/null 2>&1; echo $?)" = 2 ] || { echo "FAIL no_transcript_path_block"; fail=1; }
[ "$(inv "$T/missing.jsonl" "完成" 0)" = 2 ] || { echo "FAIL missing_transcript_block"; fail=1; }
[ "$(inv "$T/missing.jsonl" "完成" 1)" = 0 ] || { echo "FAIL missing_transcript_retry_pass"; fail=1; }
[ "$(inv "$T/missing.jsonl" "阻塞：沒有可跑的測試環境" 0)" = 0 ] || { echo "FAIL missing_transcript_blocked_prefix_pass"; fail=1; }
[ $fail = 0 ] && echo "all passed"; exit $fail
