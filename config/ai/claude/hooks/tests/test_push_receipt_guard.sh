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

[ $fail = 0 ] && echo "all passed"; exit $fail
