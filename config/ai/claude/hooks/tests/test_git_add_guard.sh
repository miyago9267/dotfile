#!/usr/bin/env bash
# git-add-guard.sh 的回歸測試（characterization）：git add . / -A 回 deny，其餘無輸出。
# 指令只以 JSON 字串餵給 hook，不會被執行。HOOK 可用環境變數覆寫（teeth check 用）。
set -u
HOOK=${HOOK:-"$(cd "$(dirname "$0")/.." && pwd)/git-add-guard.sh"}
command -v jq >/dev/null 2>&1 || { echo "FAIL 需要 jq"; exit 1; }
fail=0; n=0
# 沒有 python3 的 PATH：只放 jq、bash 與基本工具的 symlink
NOPY=$(mktemp -d); trap 'rm -rf "$NOPY"' EXIT
for b in jq bash cat sed tr awk grep; do p=$(command -v "$b" 2>/dev/null) && [ -x "$p" ] && ln -s "$p" "$NOPY/$b"; done
run() { # name expect(deny|none) command
  n=$((n + 1))
  if [ "$2" = deny_nopy ]; then
    out=$(printf '%s' "$3" | jq -Rs '{tool_input:{command:.}}' | PATH="$NOPY" bash "$HOOK" 2>/dev/null); rc=$?; set -- "$1" deny "$3"
  else
    out=$(printf '%s' "$3" | jq -Rs '{tool_input:{command:.}}' | bash "$HOOK" 2>/dev/null); rc=$?
  fi
  dec=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)
  text=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)
  ok=0
  if [ "$2" = none ]; then [ -z "$out" ] && ok=1; else [ "$dec" = "$2" ] && printf '%s' "$text" | grep -q 'git add guard' && ok=1; fi
  [ $rc = 0 ] || ok=0
  [ $ok = 1 ] || { echo "FAIL $1 expect=$2 rc=$rc dec=$dec out=$out"; fail=1; }
}

# --- 被攔 ---
run add_dot deny 'git add .'
run add_all_flag deny 'git add -A'
run add_dash_dash_dot deny 'git add -- .'
run add_dash_dash_all deny 'git add -- -A'
run add_dot_extra_spaces deny 'git   add   .'
run add_after_and deny 'cd repo && git add .'
run add_after_semicolon deny 'git status; git add -A'
run add_then_commit deny 'git add . && git commit -m "x"'
run add_piped deny 'echo x | git add -A'
run add_dot_semicolon deny 'git add .;'
# 括號與引號收尾的寫法
run add_subshell deny '(git add .)'
run add_dot_quoted deny 'git add "."'
# 只看指令位置，echo 的參數不算
run add_dot_inside_echo none 'echo never run git add .'

# --- 放行：明確路徑 ---
run add_file none 'git add README.md'
run add_two_paths none 'git add src/a.ts tests/a.test.ts'
run add_dir none 'git add src/'
run add_dot_slash_path none 'git add ./src'
run add_dash_dash_file none 'git add -- README.md'
run add_patch none 'git add -p'

# --- near-miss：長得像但不是 `.` / `-A` ---
run add_dotfile none 'git add .gitignore'
run add_dot_env_example none 'git add .env.example'
run add_dot_dir none 'git add .github/workflows/ci.yml'
run add_flag_with_suffix deny 'git add -Av'
run add_lowercase_a none 'git add -a'
run commit_all_flag none 'git commit -am "x"'
run status_dot none 'git status .'
run diff_dot none 'git diff .'
run other_add_dot none 'npm add .'
run mention_in_path none 'cat docs/git-add.md'

# 等價寫法（--all、路徑後再接 .、前面有 -C、-u .）
run add_long_all deny 'git add --all'
run add_file_then_dot deny 'git add a.txt .'
run add_dash_C deny 'git -C repo add .'
run add_force_dot deny 'git add -f .'
run add_update_dot deny 'git add -u .'

# --- R9：.ai/ 不得 stage / commit ---
run ai_add_dir deny 'git add .ai/'
run ai_add_file deny 'git add .ai/CURRENT.md'
run ai_add_force deny 'git add -f .ai/HANDOFF.md'
run ai_add_abs deny 'git add /Users/x/proj/.ai/lessons.md'
run ai_add_after_and deny 'cd r && git add src/a.ts .ai/x'
run ai_add_quoted deny 'git add ".ai/CURRENT.md"'
run ai_add_dash_C deny 'git -C repo add .ai'
run ai_commit_pathspec deny 'git commit -m "x" -- .ai/CURRENT.md'
run ai_add_bare_dir deny 'git add .ai'
run ai_commit_message_mention none 'git commit -m "docs: .ai/ 不進版控"'
run ai_add_lookalike none 'git add src/.air/x.ts docs/foo.ai README.ai.md'
run ai_add_normal none 'git add src/ai/model.ts'
run ai_status none 'git status .ai/'
run ai_diff none 'git diff -- .ai/CURRENT.md'

# --- 繞過修補（verifier 實測）：R9 的 stage 全部寫法 ---
run bp_add_all_long deny 'git add --all'
run bp_add_update_long deny 'git add --update .'
run bp_add_u deny 'git add -u'
run bp_add_u_path deny 'git add -u src'
run bp_add_bash_c deny 'bash -c "git add -A"'
run bp_add_env_prefix deny 'FOO=1 git add .'
run bp_add_abs_git deny '/usr/bin/git add .'
run bp_add_backslash_git deny '\git add -A'
run bp_add_no_pager deny 'git --no-pager add .'
run bp_add_dot_slash deny 'git add ./'
run bp_add_in_if deny 'if true; then git add .; fi'
run bp_add_subst deny 'x=$(git add -A)'
run bp_add_heredoc_ok none $'cat > n.md <<\'EOF\'\ngit add .\nEOF'
run bp_add_quoted_msg none 'git commit -m "do not git add ."'
run bp_add_src_py none 'git add src/a.py'
run bp_add_two_flags none 'git add -f -p src/a.py'
run bp_add_double_dash_path none 'git add -- src/a.py'

# --- 繞過修補：R9 的 .ai 寫法 ---
run bp_ai_cd_then_add deny 'cd .ai && git add x'
run bp_ai_cd_abs_then_add deny 'cd /Users/x/proj/.ai; git add notes.md'
run bp_ai_pushd_then_add deny 'pushd .ai >/dev/null; git add x'
run bp_ai_cd_back_ok none 'cd .ai && cd .. && git add src/a.py'
run bp_ai_cd_other_ok none 'cd docs && git add a.md'
run bp_ai_glob_q deny 'git add .a?/x'
run bp_ai_glob_bracket deny 'git add .[a]i/x'
run bp_ai_glob_star deny 'git add .a*'
run bp_ai_glob_plain_ok none 'git add src/*.py'
run bp_ai_glob_other_ok none 'git add .gi?/x'
run bp_ai_dash_C_dir deny 'git -C .ai add x'
run bp_ai_bash_c deny 'sh -c "git add .ai/x"'
run bp_ai_env deny 'env GIT_X=1 git add .ai/x'
run bp_ai_commit_am_msg_ok none 'git commit -am "notes in .ai/ dir"'
run bp_ai_commit_msg_eq_ok none 'git commit --message=".ai/ stuff"'
run bp_ai_commit_pathspec deny 'git commit -m x -- .ai/a'
run bp_ai_dash_dash_path deny 'git add -- .ai/x'

run bp_no_python deny_nopy 'git add src/a.py'

# --- 空輸入 ---
# commit -a / -am 只動已追蹤檔，.ai/ 已被 gitignore（不會被追蹤），不會加入 .ai/，所以放行
run all_commit_am_ok none 'git commit -am "fix"'
run all_commit_a_ok none 'git commit -a -m "fix"'
# git add * 由 shell 展開，不含 . 開頭的 .ai，放行
run all_add_star_ok none 'git add *'
# ':/' 與 '.' 一樣是整個 repo，比照 git add . 擋
run all_add_top_pathspec deny "git add ':/'"
run all_add_top_pathspec2 deny 'git add :/'
run all_add_top_magic deny "git add ':(top)'"

# --- -A / --all 加明確路徑：只 stage 該路徑，放行；含任何寬路徑或看不出內容的路徑照擋 ---
run all_path_ok none 'git add -A src'
run all_long_path_ok none 'git add --all src/a.py docs'
run all_path_before_flag_ok none 'git add src -A'
run all_dash_dash_path_ok none 'git add -A -- src/a.py'
run all_dash_C_path_ok none 'git -C repo add -A src'
run all_sub_glob_ok none 'git add -A src/*.py'
run all_parent_path_ok none 'git add -A ../lib'
for w in . ./ .. ../ ../.. ./. src/.. / '~' :/ ':/src' "':(top)'" "':!src'" '*' "'*'" './*' '**' '?*' '[a-z]*' '{.,src}' '$DIR' '"$DIR/src"' '$(pwd)' '`pwd`'; do
  run "all_wide $w" deny "git add -A $w"
  run "all_long_mixed $w" deny "git add --all src $w"
done
# 重導向與選項的值不是路徑
for r in '2>/dev/null' '> /dev/null' '>/tmp/log 2>&1' '>> log' '>| log' '< x' '<<< x' '2> err .' '.>log' '--chmod +x' '--pathspec-from-file list'; do
  run "all_not_path $r" deny "git add -A $r"
done
run all_path_redirect_ok none 'git add -A src 2>/dev/null'
run all_path_redirect_space_ok none 'git add -A src > /tmp/log 2>&1'
run all_dash_dash_only deny 'git add -A --'
run all_dash_dash_dot deny 'git add -A -- .'
run all_update_path deny 'git add -Au src'
run intent_dot deny 'git add -N .'
run all_ai_path deny 'git add -A .ai/x'
run all_ai_mixed deny 'git add --all src .ai'
run all_ai_cd deny 'cd .ai && git add -A x'

run empty_command none ''
for raw in '{"tool_input":{}}' 'not json'; do # stdin 不是預期格式：無輸出、exit 0
  n=$((n + 1))
  out=$(printf '%s' "$raw" | bash "$HOOK" 2>/dev/null); rc=$?
  { [ -z "$out" ] && [ $rc = 0 ]; } || { echo "FAIL raw_input '$raw' rc=$rc out=$out"; fail=1; }
done

[ $fail = 0 ] && echo "all passed ($n cases)"; exit $fail
