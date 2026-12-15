#!/usr/bin/env bash
# hook-compile-guard.py（R21）的回歸測試：寫入後的 .py 無法編譯、.sh 沒過 bash -n 時 deny；hooks 目錄以外的檔不檢查。
# 資料一律在 mktemp 目錄；路徑用 <tmp>/config/ai/claude/hooks/ 模擬 live 目錄。HOOK 可用環境變數覆寫。
set -u
HOOK=${HOOK:-"$(cd "$(dirname "$0")/.." && pwd)/hook-compile-guard.py"}
command -v jq >/dev/null 2>&1 || { echo "FAIL 需要 jq"; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
H="$T/config/ai/claude/hooks"; mkdir -p "$H/tests" "$T/other"
printf 'x = 1\nprint(x)\n' > "$H/a.py"
printf '#!/usr/bin/env bash\necho hi\n' > "$H/a.sh"
printf 'x = 1\n' > "$T/other/b.py"
fail=0; n=0
run() { # name expect(deny|none) payload-json [必含字串]
  n=$((n + 1))
  out=$(printf '%s' "$3" | python3 "$HOOK" 2>/dev/null); rc=$?
  dec=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)
  ok=0
  if [ "$2" = none ]; then [ -z "$out" ] && ok=1; else [ "$dec" = deny ] && ok=1; fi
  [ -z "${4:-}" ] || printf '%s' "$out" | grep -q -- "$4" || ok=0
  [ $rc = 0 ] || ok=0
  [ $ok = 1 ] || { echo "FAIL $1 expect=$2 rc=$rc out=$out"; fail=1; }
}
mkp() { jq -n --arg t "$1" --argjson i "$2" '{tool_name:$t,tool_input:$i}'; }

run write_py_syntax_error deny "$(mkp Write "$(jq -n --arg f "$H/a.py" '{file_path:$f,content:"def f(:\n  pass\n"}')")" 'a.py'
run write_py_ok none "$(mkp Write "$(jq -n --arg f "$H/a.py" '{file_path:$f,content:"def f():\n  pass\n"}')")"
run write_new_py_error deny "$(mkp Write "$(jq -n --arg f "$H/new.py" '{file_path:$f,content:"if True\n  pass\n"}')")"
run write_sh_error deny "$(mkp Write "$(jq -n --arg f "$H/a.sh" '{file_path:$f,content:"if true; then\n echo hi\n"}')")"
run write_sh_ok none "$(mkp Write "$(jq -n --arg f "$H/a.sh" '{file_path:$f,content:"if true; then\n echo hi\nfi\n"}')")"
run write_tests_dir_error deny "$(mkp Write "$(jq -n --arg f "$H/tests/t.sh" '{file_path:$f,content:"fi\n"}')")"
run edit_breaks_py deny "$(mkp Edit "$(jq -n --arg f "$H/a.py" '{file_path:$f,old_string:"print(x)",new_string:"print(x"}')")" 'a.py'
run edit_ok_py none "$(mkp Edit "$(jq -n --arg f "$H/a.py" '{file_path:$f,old_string:"x = 1",new_string:"x = 2"}')")"
run edit_old_not_found none "$(mkp Edit "$(jq -n --arg f "$H/a.py" '{file_path:$f,old_string:"nope",new_string:"def ("}')")"
run multiedit_second_breaks deny "$(mkp MultiEdit "$(jq -n --arg f "$H/a.py" '{file_path:$f,edits:[{old_string:"x = 1",new_string:"x = 2"},{old_string:"print(x)",new_string:"print(("}]}')")"
run multiedit_ok none "$(mkp MultiEdit "$(jq -n --arg f "$H/a.py" '{file_path:$f,edits:[{old_string:"x = 1",new_string:"x = 2"},{old_string:"print(x)",new_string:"print(x + 1)"}]}')")"
run outside_hooks_dir_broken none "$(mkp Write "$(jq -n --arg f "$T/other/b.py" '{file_path:$f,content:"def f(:\n"}')")"
run hooks_dir_markdown none "$(mkp Write "$(jq -n --arg f "$H/README.md" '{file_path:$f,content:"def f(:\n"}')")"
run other_tool none "$(mkp Read "$(jq -n --arg f "$H/a.py" '{file_path:$f}')")"
n=$((n + 1)); out=$(printf 'not json' | python3 "$HOOK" 2>/dev/null); rc=$?
{ [ -z "$out" ] && [ $rc = 0 ]; } || { echo "FAIL bad_json"; fail=1; }
# R29：deny 訊息有可走的路
n=$((n + 1)); t=$(printf '%s' "$(mkp Write "$(jq -n --arg f "$H/a.py" '{file_path:$f,content:"def f(:\n"}')")" | python3 "$HOOK")
printf '%s' "$t" | grep -q 'worktree' || { echo "FAIL r29_path"; fail=1; }
[ $fail = 0 ] && echo "all passed ($n cases)"; exit $fail
