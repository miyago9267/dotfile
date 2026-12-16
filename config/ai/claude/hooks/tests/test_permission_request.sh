#!/usr/bin/env bash
# permission-request.py（PermissionRequest hook）的回歸測試：只餵 payload，不執行任何被測指令。
# 紀錄檔、假 repo 一律 mktemp；HOOK 可用環境變數覆寫（mutation gate 用）。
set -u
HOOK=${HOOK:-"$(cd "$(dirname "$0")/.." && pwd)/permission-request.py"}
command -v jq >/dev/null 2>&1 || { echo "FAIL 需要 jq"; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export PERMISSION_REQUESTS_LOG="$T/log.jsonl"
export PERMISSION_REQUEST_BUDGET=10   # run-all 平行跑時 pre-bash 會變慢；逾時案例另外設 1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
W="$T/work"; mkdir -p "$W"
# 假 kubeconfig：不讓測試吃到執行機器的 current-context；只寫檔，不連線。
cat > "$T/kubeconfig" <<'EOF'
apiVersion: v1
kind: Config
current-context: gke_x_production
clusters:
- name: gke_x_production
  cluster:
    server: https://127.0.0.1:1
contexts:
- name: gke_x_production
  context:
    cluster: gke_x_production
    user: fake
users:
- name: fake
  user:
    token: fake
EOF
export KUBECONFIG="$T/kubeconfig"
fail=0
bad() { echo "FAIL $*"; fail=1; }

payload() { # tool cwd command-or-path → JSON
  jq -nc --arg t "$1" --arg c "$2" --arg x "$3" '{session_id:"S1",hook_event_name:"PermissionRequest",permission_mode:"auto",tool_name:$t,cwd:$c,
    tool_input:(if $t=="Bash" then {command:$x} else {file_path:$x,content:"x"} end)}'
}
beh() { jq -r '.hookSpecificOutput.decision.behavior // empty' 2>/dev/null; }

check() { # name expect(allow|deny|none) payload-json [message-pattern]
  local out b rc
  out=$(printf '%s' "$3" | python3 "$HOOK" 2>/dev/null); rc=$?
  b=$(printf '%s' "$out" | beh)
  [ $rc = 0 ] || bad "$1 rc=$rc"
  case "$2" in
    none) [ -z "$out" ] || bad "$1 expect=none out=$out" ;;
    *) [ "$b" = "$2" ] || bad "$1 expect=$2 got=$b out=$out" ;;
  esac
  if [ -n "${4:-}" ]; then
    printf '%s' "$out" | jq -r '.hookSpecificOutput.decision.message // empty' | grep -q "$4" || bad "$1 message 缺 $4：$out"
  fi
}
bashp() { payload Bash "$W" "$1"; }
editp() { jq -nc --arg w "$W" --arg t "$1" --arg f "$2" --arg o "$3" --arg n "$4" \
  '{session_id:"S1",tool_name:$t,cwd:$w,tool_input:{file_path:$f,old_string:$o,new_string:$n,content:$n}}'; }

# --- allow ---
check docker_compose allow "$(bashp 'docker compose up -d')"
check ls_plain allow "$(bashp 'ls -la')"
check rm_inside_project allow "$(bashp 'rm -rf ./build')"
check rm_in_tmp allow "$(bashp 'rm -rf /tmp/some-scratch-dir')"
check push_plain allow "$(bashp 'git push origin main')"   # W 不是 git repo，push-receipt-guard 靜默放行
check edit_plain allow "$(payload Edit "$W" "$W/a.txt")"
check edit_settings_nonperm allow "$(editp Edit /x/.claude/settings.json '"theme": "a"' '"theme": "b"')"

# --- deny（關卡類，訊息要有「阻塞」）---
check force_push deny "$(bashp 'git push --force origin main')" '阻塞'
check force_push_f deny "$(bashp 'git push -f origin main')" '阻塞'
check force_with_lease deny "$(bashp 'git -C repo push --force-with-lease origin main')" '阻塞'
check plus_refspec deny "$(bashp 'git push origin +main')" '阻塞'
check delete_remote_branch deny "$(bashp 'git push origin --delete old')" '阻塞'
check delete_remote_colon deny "$(bashp 'git push origin :old')" '阻塞'
check release deny "$(bashp 'npm publish')" '阻塞'
check gh_release deny "$(bashp 'gh release create v1')" '阻塞'
check prod_kubectl deny "$(bashp 'kubectl --context prod-gke delete pod x')" '阻塞'
# 判斷依據是 context 名稱（ops-write-guard 不看 namespace），所以 current-context 必須是正式環境名稱。
check prod_context deny "$(bashp 'kubectl -n production apply -f x.yaml')" '阻塞'
check prod_kubectl_gate deny "$(bashp 'kubectl --context prod-x delete pod a')" '阻塞'
out=$(printf '%s' "$(bashp 'kubectl --context prod-x delete pod a')" | python3 "$HOOK" 2>/dev/null)
case "$out" in *'阻塞：阻塞'*) bad "prod_kubectl_double_prefix $out" ;; esac
check secret_read deny "$(bashp 'cat ~/.ssh/id_rsa')" '阻塞'
check rm_outside deny "$(bashp "rm -rf $HOME/some-other-dir")" '阻塞'
check rm_dotdot_defers none "$(bashp 'rm -rf ../elsewhere')"   # 我們的關卡放行（在暫存目錄），destructive-guard 會 deny，交回對話框
check rm_unresolved_var_gate deny "$(bashp 'rm -rf $UNKNOWN_DIR')" '阻塞：'   # 無法解析的變數目標視為專案外的刪除
check rm_mktemp_var_allows allow "$(bashp 'T=$(mktemp -d); touch "$T/a"; rm -rf "$T"')"
check cd_then_rm_outside deny "$(bashp "cd $HOME && rm -rf x")" '阻塞'
check rm_unknown_var deny "$(bashp 'rm -rf "$SOMEDIR/x"')" '阻塞'
check bypass_flag deny "$(bashp 'claude --dangerously-skip-permissions')" '阻塞'
check settings_bash deny "$(bashp "sed -i 's/auto/bypassPermissions/' ~/.claude/settings.json; echo defaultMode")" '阻塞'
check settings_edit deny "$(editp Edit /x/.claude/settings.json '"defaultMode": "auto"' '"defaultMode": "bypassPermissions"')" '阻塞'
check settings_write deny "$(editp Write /x/claude/settings.json '' '{"permissions":{"allow":["Bash(*)"]}}')" '阻塞'

# --- 不輸出（交回對話框）---
check other_tool none "$(payload AskUserQuestion "$W" x)"
check bad_json none 'not json'
check empty_stdin none ''

# push-receipt-guard 擋下（有未驗證的 .sh 提交要推）-> 不 allow
R="$T/repo"; git init -q -b main "$R" && git init -q --bare "$T/r.git" && git -C "$R" remote add origin "$T/r.git"
( cd "$R" && printf 'echo a\n' > a.sh && git add a.sh && git commit -qm base && git push -q origin main \
  && echo b >> a.sh && git commit -qam c )
check push_guard_deny_defers none "$(payload Bash "$R" 'git push origin main')"

# guard 例外 / 逾時 / 垃圾輸出 -> 不輸出
printf '#!/bin/bash\nexit 1\n' > "$T/failing.sh"
export PERMREQ_PRE_BASH="$T/failing.sh"
check guard_exception none "$(bashp 'docker compose up -d')"
printf '#!/bin/bash\nsleep 6\n' > "$T/slow.sh"
export PERMREQ_PRE_BASH="$T/slow.sh" PERMISSION_REQUEST_BUDGET=1
s=$(date +%s); check guard_timeout none "$(bashp 'docker compose up -d')"; e=$(date +%s)
[ $((e - s)) -le 3 ] || bad "guard_timeout 用了 $((e - s)) 秒"
printf '#!/bin/bash\necho not-json\n' > "$T/garbage.sh"
export PERMREQ_PRE_BASH="$T/garbage.sh"
check guard_garbage none "$(bashp 'docker compose up -d')"
unset PERMREQ_PRE_BASH PERMISSION_REQUEST_BUDGET

# --- 紀錄 ---
[ -s "$PERMISSION_REQUESTS_LOG" ] || bad "紀錄檔沒有內容"
n=$(wc -l <"$PERMISSION_REQUESTS_LOG" | tr -d ' ')
bad_lines=$(jq -c 'select((.t|type)!="string" or (.tool|type)!="string" or (.cmd|length)>120 or (.decision|type)!="string" or (.reason|type)!="string" or .session_id==null)' "$PERMISSION_REQUESTS_LOG" | wc -l | tr -d ' ')
[ "$bad_lines" = 0 ] || bad "紀錄欄位不齊或 cmd 超過 120 字（$bad_lines 行）"
for d in allow deny defer error; do
  jq -e -s --arg d "$d" 'map(select(.decision==$d))|length>0' "$PERMISSION_REQUESTS_LOG" >/dev/null || bad "紀錄沒有 decision=$d"
done
long=$(printf 'echo %0200d' 0)
: >"$PERMISSION_REQUESTS_LOG"
bashp "$long" | python3 "$HOOK" >/dev/null 2>&1
[ "$(jq -r '.cmd|length' "$PERMISSION_REQUESTS_LOG")" = 120 ] || bad "cmd 沒截成 120 字"
[ "$(jq -r '.session_id' "$PERMISSION_REQUESTS_LOG")" = S1 ] || bad "session_id 沒記"

[ $fail = 0 ] && echo "all passed ($n log lines)"; exit $fail
