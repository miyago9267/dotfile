#!/usr/bin/env bash
# bash-write-tracker.py + completion-evidence-guard.py 的 Bash 改檔回歸測試。
# 只用 mktemp 假 repo；BASH_WRITE_STATE 指到暫存目錄，不碰真的 ~/.claude/state。
set -u
HD="$(cd "$(dirname "$0")/.." && pwd)"
TRK="$HD/bash-write-tracker.py"; GUARD="$HD/completion-evidence-guard.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export BASH_WRITE_STATE="$T/state"
fail=0
ok() { [ "$2" = 0 ] || { echo "FAIL $1"; fail=1; }; }

REPO="$T/repo"; mkdir -p "$REPO/sub" && cd "$REPO" || exit 1
git init -q . && git config user.email t@t && git config user.name t
printf 'echo a\n' > a.sh; printf 'doc\n' > n.md; printf 'x\n' > keep.txt; printf 'dirty0\n' > dirty.sh
git add a.sh n.md keep.txt dirty.sh && git commit -qm init
printf 'dirty1\n' > dirty.sh   # pre 時就已經是髒的

hook() { # mode id cwd
  python3 -c 'import json,sys; print(json.dumps({"session_id":"S","tool_use_id":sys.argv[1],"cwd":sys.argv[2]}))' "$2" "$3" | python3 "$TRK" "$1"
}
WRITES="$BASH_WRITE_STATE/S/writes.jsonl"
guard() { # id command [is_error 0|1] → 以 transcript 跑 guard，回傳 exit code
  python3 - "$T/tr.jsonl" "$1" "$2" "${3:-0}" <<'PY'
import json, sys
out, tid, cmd, err = sys.argv[1:5]
rows = [{"type": "user", "message": {"role": "user", "content": "做事"}},
        {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": tid, "name": "Bash", "input": {"command": cmd}}]}},
        {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": tid, "content": "ok", "is_error": err == "1"}]}}]
open(out, "w").write("\n".join(json.dumps(r) for r in rows) + "\n")
PY
  printf '{"session_id":"S","transcript_path":"%s","last_assistant_message":"好了"}' "$T/tr.jsonl" | python3 "$GUARD" 2>"$T/err" >/dev/null
}

# 1 sed 改 .sh（pre 已髒的檔案沒再變、子目錄 cwd）→ 記錄且 guard 擋下
hook pre t1 "$REPO/sub"; ok pre_rc $?
sed -i.bak 's/echo a/echo b/' a.sh; rm -f a.sh.bak
hook post t1 "$REPO/sub"; ok post_rc $?
grep -q '"tool_use_id": "t1"' "$WRITES" && grep -q '"a.sh"' "$WRITES" && ! grep -q 'dirty.sh' "$WRITES" || { echo "FAIL records_a_sh"; fail=1; }
[ ! -e "$BASH_WRITE_STATE/S/t1.json" ] || { echo "FAIL pre_file_removed"; fail=1; }
guard t1 "sed -i s/a/b/ a.sh"; rc=$?
{ [ $rc = 2 ] && grep -q 'Bash 改了 a.sh' "$T/err"; } || { echo "FAIL guard_blocks_rc=$rc"; fail=1; }
# 2 同一個 Bash 本身是驗證 → 驗證優先
guard t1 "bash tests/test_a.sh"; [ $? = 0 ] || { echo "FAIL verify_wins"; fail=1; }

# 3 只改 .md → 記錄但 guard 放行；新檔案也會被抓到
hook pre t2 "$REPO"; printf 'more\n' >> n.md; hook post t2 "$REPO"
grep -q '"t2"' "$WRITES" || { echo "FAIL md_recorded"; fail=1; }
guard t2 "cat >> n.md"; [ $? = 0 ] || { echo "FAIL md_only_pass"; fail=1; }
hook pre t3 "$REPO"; printf 'print(1)\n' > new.py; hook post t3 "$REPO"
grep -q 'new.py' "$WRITES" || { echo "FAIL new_file"; fail=1; }

# 4 被還原到乾淨、刪除也算變
hook pre t4 "$REPO"; git checkout -q -- dirty.sh; rm keep.txt; hook post t4 "$REPO"
grep '"t4"' "$WRITES" | grep -q 'dirty.sh' && grep '"t4"' "$WRITES" | grep -q 'keep.txt' || { echo "FAIL revert_delete"; fail=1; }

# 5 沒改任何檔 → 不記錄
before=$(wc -l < "$WRITES")
hook pre t5 "$REPO"; hook post t5 "$REPO"
[ "$(wc -l < "$WRITES")" = "$before" ] || { echo "FAIL no_change_no_record"; fail=1; }
guard t5 "ls"; [ $? = 0 ] || { echo "FAIL no_write_pass"; fail=1; }

# 5b 並行：Bash 期間其他 agent 用 Edit 改 sh、另一個 agent 的 Bash 也改檔 → 不算這次 Bash 的
edit() { # agent path
  python3 -c 'import json,sys; print(json.dumps({"session_id":"S","agent_id":sys.argv[1],"tool_input":{"file_path":sys.argv[2]}}))' "$1" "$2" | python3 "$TRK" edit
}
ahook() { # mode id agent
  python3 -c 'import json,sys; print(json.dumps({"session_id":"S","tool_use_id":sys.argv[1],"cwd":sys.argv[2],"agent_id":sys.argv[3]}))' "$2" "$REPO" "$3" | python3 "$TRK" "$1"
}
ahook pre t6 ""; printf 'by sub\n' > sub_edit.sh; edit sub1 "$REPO/sub_edit.sh"; ahook post t6 ""
! grep -q '"t6"' "$WRITES" || { echo "FAIL concurrent_other_edit_not_mine"; fail=1; }
guard t6 "ssh host uptime"; [ $? = 0 ] || { echo "FAIL concurrent_edit_guard_pass"; fail=1; }
ahook pre t7 ""; printf 'mine\n' > mine.sh; edit sub1 "$REPO/sub_edit.sh"; ahook post t7 ""
grep '"t7"' "$WRITES" | grep -q 'mine.sh' || { echo "FAIL own_write_kept_despite_other_edit"; fail=1; }
# 同 agent 自己用 Edit 改的路徑照算（不扣）
ahook pre t8 ""; printf 'x\n' > same.sh; edit main "$REPO/same.sh"; ahook post t8 ""
grep -q '"t8"' "$WRITES" || { echo "FAIL same_agent_edit_counts"; fail=1; }
# 其他 agent 的 Bash 時間窗重疊且改同一路徑 → guard 不歸給自己
ahook pre t9 main; ahook pre t10 sub2; printf 'z\n' > shared.sh; ahook post t9 main; ahook post t10 sub2
guard t9 "ssh host sleep 1"; [ $? = 0 ] || { echo "FAIL concurrent_other_bash"; fail=1; }

# 5c 指令失敗（PostToolUseFailure → fail）：有改檔照記、沒改檔不記，pre 檔都清掉
hook pre f1 "$REPO"; printf 'x\n' > failed.sh; hook fail f1 "$REPO"
grep '"f1"' "$WRITES" | grep -q 'failed.sh' || { echo "FAIL fail_mode_records"; fail=1; }
before=$(wc -l < "$WRITES")
hook pre f2 "$REPO"; hook fail f2 "$REPO"
[ "$(wc -l < "$WRITES")" = "$before" ] || { echo "FAIL fail_mode_no_change"; fail=1; }
[ ! -e "$BASH_WRITE_STATE/S/f1.json" ] && [ ! -e "$BASH_WRITE_STATE/S/f2.json" ] || { echo "FAIL fail_mode_pre_removed"; fail=1; }
# 主流程：失敗的非驗證指令改檔要擋；失敗的驗證指令不算驗證，改了檔一樣要擋
guard f1 "sed -i s/a/b/ failed.sh && false" 1; [ $? = 2 ] || { echo "FAIL fail_mode_main_blocks"; fail=1; }
guard f1 "bash tests/test_a.sh" 1; [ $? = 2 ] || { echo "FAIL fail_mode_main_failed_verify_blocks"; fail=1; }
# settings.json：成功走 post、失敗走 fail，逾時相同
python3 - "$HD/../settings.json" <<'PY' || { echo "FAIL settings_registration"; fail=1; }
import json, sys
hooks = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
def reg(event):
    return [(h["command"].rsplit(" ", 1)[-1], h["timeout"]) for g in hooks[event] if g.get("matcher") == "Bash"
            for h in g["hooks"] if "bash-write-tracker.py" in h["command"]]
post, failure = reg("PostToolUse"), reg("PostToolUseFailure")
sys.exit(0 if [m for m, _ in post] == ["post"] and failure == [("fail", post[0][1])] else 1)
PY

# 6 非 git 目錄 → 靜默 exit 0、不建任何狀態
mkdir "$T/plain"
out=$(hook pre n1 "$T/plain" 2>&1); rc=$?
{ [ $rc = 0 ] && [ -z "$out" ] && [ ! -e "$BASH_WRITE_STATE/S/n1.json" ]; } || { echo "FAIL non_git rc=$rc out=$out"; fail=1; }
out=$(hook post n1 "$T/plain" 2>&1); [ $? = 0 ] && [ -z "$out" ] || { echo "FAIL non_git_post"; fail=1; }
# 7 壞輸入 → exit 0 無輸出
out=$(printf 'not json' | python3 "$TRK" pre 2>&1); [ $? = 0 ] && [ -z "$out" ] || { echo "FAIL bad_json"; fail=1; }

[ $fail = 0 ] && echo "all passed"; exit $fail
