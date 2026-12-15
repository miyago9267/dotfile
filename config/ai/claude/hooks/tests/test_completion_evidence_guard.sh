#!/usr/bin/env bash
# completion-evidence-guard.py 的回歸測試：本回合改了程式檔、之後沒有驗證就停 → exit 2，其他情況放行。
set -u
HOOK="$(cd "$(dirname "$0")/.." && pwd)/completion-evidence-guard.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0

# transcript 由簡寫產生：U=真 user 訊息、R=tool_result、E:path=Edit、W:path=Write、B:cmd=Bash、A:type=Agent、N:描述=背景 Agent 完成通知（真 user 訊息）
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
    elif k == "N":
        rows.append({"type": "user", "message": {"role": "user", "content": f"<task-notification>\n<task-id>a1</task-id>\n<status>completed</status>\n<summary>Agent \"{v}\" finished</summary>\n<result>done</result>\n</task-notification>"}})
    elif k == "R":
        rows.append({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": f"t{i}", "content": "ok"}]}})
    else:
        name, inp = {
            "E": ("Edit", {"file_path": v}), "W": ("Write", {"file_path": v}),
            "M": ("MultiEdit", {"file_path": v}), "B": ("Bash", {"command": v}),
            "A": ("Agent", {"subagent_type": v, "prompt": "x"}),
        }[k]
        rows.append({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": f"t{i}", "name": name, "input": inp}]}})
        rows.append({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": f"t{i}", "content": "ok"}]}})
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
