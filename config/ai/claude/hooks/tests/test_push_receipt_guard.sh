#!/usr/bin/env bash
# push-receipt-guard.py + bash-write-tracker.py（驗證收據）的回歸測試。
# 只用 mktemp 假 repo 與本機 bare remote；RECEIPT_STATE、BASH_WRITE_STATE 指到暫存目錄；guard 只被餵 payload，不實際推送。
set -u
HD="$(cd "$(dirname "$0")/.." && pwd)"
TRK="$HD/bash-write-tracker.py"; GRD="$HD/push-receipt-guard.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export BASH_WRITE_STATE="$T/state" RECEIPT_STATE="$T/receipts"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
fail=0
n=0
ck() { [ "$2" = 0 ] || { echo "FAIL $1"; fail=1; }; }

newrepo() { # 名稱 → R=假 repo，baseline 已推到本機 bare remote
  R="$T/$1"; mkdir -p "$R" "$T/$1.git" && git init -q --bare "$T/$1.git" && cd "$R" || exit 1
  git init -q -b main . && git remote add origin "$T/$1.git"
  printf 'echo a\n' > a.sh; printf 'echo o\n' > other.sh; mkdir -p tests; printf 'true\n' > tests/t.sh
  git add a.sh other.sh tests/t.sh && git commit -qm base && git push -q origin main
}
trk() { # mode id cwd command
  python3 -c 'import json,sys; print(json.dumps({"session_id":"S","tool_use_id":sys.argv[1],"cwd":sys.argv[2],"tool_input":{"command":sys.argv[3]}}))' "$2" "$3" "$4" | python3 "$TRK" "$1"
}
verify() { n=$((n+1)); trk pre "v$n" "$1" "bash tests/t.sh"; trk post "v$n" "$1" "bash tests/t.sh"; }
guard() { # cwd command → stdout
  python3 -c 'import json,sys; print(json.dumps({"session_id":"S","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2" | python3 "$GRD"
}
denied() { guard "$1" "$2" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)["hookSpecificOutput"]["permissionDecision"]=="deny" else 1)' 2>/dev/null; }
quiet() { [ -z "$(guard "$1" "$2")" ]; }
commit() { git add "$@" && git commit -qm c; }

# 1 沒收據、提交 .sh → deny
newrepo r1; echo b >> a.sh; commit a.sh
denied "$R" "git push"; ck no_receipt_deny $?
# 2 驗證後提交 → 放行（pre 時內容已含未提交的修改）
newrepo r2; echo b >> a.sh; verify "$R"; commit a.sh
quiet "$R" "git push origin main"; ck verified_allow $?
# 3 驗證後又改 a.sh 再提交 → deny
newrepo r3; echo b >> a.sh; verify "$R"; echo c >> a.sh; commit a.sh
denied "$R" "git push"; ck changed_after_verify_deny $?
# 4 只有 .md → 放行
newrepo r4; echo d > n.md; commit n.md
quiet "$R" "git push"; ck md_only_allow $?
# 5 沒有要推的提交 → 放行
newrepo r5
quiet "$R" "git push"; ck nothing_to_push_allow $?
# 6 收據來自另一個 repo（內容相同）→ deny
newrepo r6a; echo b >> a.sh; verify "$R"
newrepo r6b; echo b >> a.sh; commit a.sh
denied "$R" "git push"; ck other_repo_receipt_deny $?
# 7 驗證時工作區有別的未提交改動，只提交 a.sh → 放行
newrepo r7; echo b >> a.sh; echo x >> other.sh; verify "$R"; commit a.sh
quiet "$R" "git push"; ck dirty_unrelated_allow $?
# 8 commit && push 同一個指令 → deny（即使已驗證）
newrepo r8; echo b >> a.sh; verify "$R"
denied "$R" "git add a.sh && git commit -m x && git push"; ck commit_and_push_deny $?
# 9 只有 pre 沒有 post（驗證失敗）→ deny
newrepo r9; echo b >> a.sh; trk pre f1 "$R" "bash tests/t.sh"; commit a.sh
denied "$R" "git push"; ck failed_verify_deny $?
# 9b 驗證失敗走 fail：不論有沒有改檔都沒有收據、推送仍擋；改檔有記錄，沒改檔不記
receipts() { cat "$RECEIPT_STATE"/*.jsonl 2>/dev/null | wc -l | tr -d ' '; }
newrepo r9b; echo b >> a.sh; r0=$(receipts)
trk pre f2 "$R" "bash tests/t.sh"; echo c >> other.sh; trk fail f2 "$R" "bash tests/t.sh"
grep '"f2"' "$BASH_WRITE_STATE/S/writes.jsonl" | grep -q 'other.sh'; ck failed_verify_write_recorded $?
git checkout -q other.sh; commit a.sh   # HEAD 與 pre 時的 tree 相同，若誤發收據就會放行
[ "$(receipts)" = "$r0" ]; ck failed_verify_write_no_receipt $?
denied "$R" "git push"; ck failed_verify_write_deny $?
newrepo r9c; echo b >> a.sh; trk pre f3 "$R" "bash tests/t.sh"; trk fail f3 "$R" "bash tests/t.sh"; commit a.sh
! grep -q '"f3"' "$BASH_WRITE_STATE/S/writes.jsonl"; ck failed_verify_nowrite_not_recorded $?
[ "$(receipts)" = "$r0" ]; ck failed_verify_nowrite_no_receipt $?
denied "$R" "git push"; ck failed_verify_nowrite_deny $?
# 對照：成功的驗證同時改檔，改檔紀錄與收據都在
newrepo r9d; echo b >> a.sh; trk pre s1 "$R" "bash tests/t.sh"; echo c >> other.sh; trk post s1 "$R" "bash tests/t.sh"
grep '"s1"' "$BASH_WRITE_STATE/S/writes.jsonl" | grep -q 'other.sh'; ck ok_verify_write_recorded $?
[ "$(receipts)" = "$((r0 + 1))" ]; ck ok_verify_receipt $?
git checkout -q other.sh; commit a.sh; quiet "$R" "git push"; ck ok_verify_allow $?
# 9c 背景執行或前景逾時轉背景：post 帶 backgroundTaskId，結果未知 → 沒有收據、推送仍擋，改檔照記
rpost() { # id cwd tool_response(JSON)
  python3 -c 'import json,sys; print(json.dumps({"session_id":"S","tool_use_id":sys.argv[1],"cwd":sys.argv[2],"tool_input":{"command":"bash tests/t.sh"},"tool_response":json.loads(sys.argv[3])}))' "$1" "$2" "$3" | python3 "$TRK" post
}
newrepo r9e; echo b >> a.sh; r0=$(receipts)
trk pre bg1 "$R" "bash tests/t.sh"; echo c >> other.sh; rpost bg1 "$R" '{"stdout":"","backgroundTaskId":"b1"}'
grep '"bg1"' "$BASH_WRITE_STATE/S/writes.jsonl" | grep -q 'other.sh'; ck background_write_recorded $?
git checkout -q other.sh; commit a.sh
[ "$(receipts)" = "$r0" ]; ck background_no_receipt $?
denied "$R" "git push"; ck background_deny $?
# 欄位為空、缺少或 tool_response 是字串 → 收據照舊
i=0
for resp in '{"stdout":"ok","backgroundTaskId":""}' '{"backgroundTaskId":null}' '{"stdout":"ok"}' '"backgroundTaskId"'; do
  i=$((i+1)); newrepo "r9f$i"; echo b >> a.sh; r0=$(receipts)
  trk pre "fg$i" "$R" "bash tests/t.sh"; rpost "fg$i" "$R" "$resp"; commit a.sh
  [ "$(receipts)" = "$((r0 + 1))" ]; ck "foreground_receipt_$i" $?
  quiet "$R" "git push"; ck "foreground_allow_$i" $?
done
# 10 從別的 cwd 找到正確 repo
newrepo r10; echo b >> a.sh; verify "$R"; commit a.sh   # r10：有收據
newrepo r10b; echo b >> a.sh; commit a.sh                # r10b：沒收據
OUT="$T/outside"; mkdir -p "$OUT"
quiet "$OUT" "git -C $T/r10 push"; ck dashC_allow $?
denied "$OUT" "git -C $T/r10b push"; ck dashC_deny $?
quiet "$OUT" "cd $T/r10 && git push"; ck cd_allow $?
denied "$OUT" "cd $T/r10b && git push origin main"; ck cd_deny $?
quiet "$T/r10b" "git -C ../r10 push"; ck dashC_relative_allow $?
# 11 gh pr create 同規則
denied "$T/r10b" "gh pr create --fill"; ck pr_deny $?
quiet "$T/r10" "gh pr create --fill"; ck pr_allow $?
# 12 非 push 指令、非 git 目錄 → 無輸出
quiet "$T/r10b" "git status && ls"; ck non_push_quiet $?
quiet "$OUT" "git push"; ck non_git_quiet $?
# 13 infra 類驗證指令也能產生收據
newrepo r13; echo b >> a.sh; trk pre i1 "$R" "terraform validate"; trk post i1 "$R" "terraform validate"; commit a.sh
quiet "$R" "git push"; ck infra_verify_allow $?

# 14 收據歸屬由指令的 cd 決定：cwd 在 A、驗證的是 B → 只有 B 的推送放行
newrepo ra; RA=$R; echo b >> a.sh; git -C "$RA" commit -qam a
newrepo rb; RB=$R; echo b >> a.sh
trk pre c1 "$RA" "cd $RB && bash tests/t.sh"; trk post c1 "$RA" "cd $RB && bash tests/t.sh"
git -C "$RB" commit -qam b
quiet "$RB" "git push origin main"; ck cd_receipt_repo_b_allow $?
denied "$RA" "git push origin main"; ck cd_receipt_repo_a_deny $?
# 15 python3 tools/run_tests.py 產生收據
newrepo rt; echo b >> a.sh; trk pre c2 "$R" "python3 tools/run_tests.py"; trk post c2 "$R" "python3 tools/run_tests.py"; commit a.sh
quiet "$R" "git push"; ck run_tests_receipt_allow $?
# 16 驗證指令 cd 到非 git 目錄 → 不記收據
newrepo rn; echo b >> a.sh; commit a.sh
trk pre c3 "$R" "cd $OUT && bash tests/t.sh"; trk post c3 "$R" "cd $OUT && bash tests/t.sh"
denied "$R" "git push"; ck cd_non_git_no_receipt_deny $?

# 17 只是「提到」驗證字樣（heredoc、引號、echo）不記收據
nr() { # 名稱 指令：pre+post 後，在 r 的 HEAD 提交，確認沒有收據（deny）
  newrepo "$1"; echo b >> a.sh; trk pre m1 "$R" "$2"; trk post m1 "$R" "$2"; commit a.sh
  denied "$R" "git push"; ck "$1" $?
}
nr mention_heredoc $'cat x.jsonl; python3 - <<\'EOF\'\nVERIFY_CMD = pytest\nbash tests/run-all.sh\nEOF'
nr mention_squote "P='{\"command\":\"bash tests/run-all.sh\"}'; echo \"\$P\" | python3 tracker.py pre"
nr mention_echo 'echo pytest'
nr mention_commit_msg 'git commit -m "run pytest and go test"'
# 18 在指令位置執行才記收據
yes_r() { # 名稱 指令
  newrepo "$1"; echo b >> a.sh; c=${2//%R/$R}; w=$R; [ "$c" = "$2" ] || w=$OUT; trk pre m2 "$w" "$c"; trk post m2 "$w" "$c"; commit a.sh
  quiet "$R" "git push"; ck "$1" $?
}
yes_r exec_cd_runall 'cd %R && bash tests/run-all.sh >/dev/null 2>&1'
yes_r exec_env_pytest 'FOO=1 pytest -q'
yes_r exec_time_wrapper 'time bash tests/t.sh | tail -n 3'
# 19 git status 失敗（逾時）時 pre 檔照寫、收據照記
SHIM="$T/shim"; mkdir -p "$SHIM"; REALGIT=$(command -v git)
printf '#!/bin/sh\ncase " $* " in *" status "*) exit 1;; esac\nexec %s "$@"\n' "$REALGIT" > "$SHIM/git"; chmod +x "$SHIM/git"
newrepo rs; echo b >> a.sh
PATH="$SHIM:$PATH" trk pre s1 "$R" "bash tests/t.sh"; PATH="$SHIM:$PATH" trk post s1 "$R" "bash tests/t.sh"; commit a.sh
quiet "$R" "git push"; ck status_fail_receipt_allow $?

# 20 R2：repo 內出錯一律 deny，非 repo 放行
newrepo rerr; echo b >> a.sh; commit a.sh
SLOW="$T/slow"; mkdir -p "$SLOW"; printf '#!/bin/sh\nsleep 3\n' > "$SLOW/git"; chmod +x "$SLOW/git"
slow_guard() { # cwd command → stdout；git 全部卡住，預算縮成 1 秒
  python3 -c 'import json,sys; print(json.dumps({"session_id":"S","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2" | PATH="$SLOW:$PATH" PUSH_GUARD_BUDGET=1 python3 "$GRD"
}
slow_guard "$T/rerr" "git push" | grep -q '"deny"'; ck git_timeout_in_repo_deny $?
# git 全卡住時無法確認是不是 repo：算在 repo 裡（deny）；這裡只確認非 push 指令不受影響
[ -z "$(slow_guard "$T/rerr" "git status")" ]; ck git_timeout_non_push_quiet $?
# 收據檔讀不到（非 UTF-8）→ deny，即使內容其實已驗證
newrepo rbad; echo b >> a.sh; verify "$R"; commit a.sh
python3 - "$R" <<'PY'
import hashlib, os, subprocess, sys
r = sys.argv[1]
common = os.path.realpath(os.path.join(r, subprocess.run(["git", "rev-parse", "--git-common-dir"], cwd=r, capture_output=True, text=True).stdout.strip()))
f = os.path.join(os.environ["RECEIPT_STATE"], hashlib.sha1(common.encode()).hexdigest()[:16] + ".jsonl")
with open(f, "ab") as fh:
    fh.write(b"\xff\xfe\n")
PY
denied "$R" "git push"; ck unreadable_receipt_deny $?
# payload 壞掉且 cwd 在 repo 內 → deny；在非 repo → 放行
(cd "$T/rerr" && printf 'not json' | python3 "$GRD" | grep -q '"deny"'); ck bad_payload_in_repo_deny $?
(cd "$OUT" && [ -z "$(printf 'not json' | python3 "$GRD")" ]); ck bad_payload_non_repo_allow $?
# 沒有 HEAD 的新 repo 放行
mkdir -p "$T/empty" && git -C "$T/empty" init -q -b main
quiet "$T/empty" "git push"; ck no_head_allow $?

[ $fail = 0 ] && echo "all passed"; exit $fail
