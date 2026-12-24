#!/usr/bin/env bash
# shell_cmd.py 的單元測試：argv 模式印出每個實際執行指令的 argv（JSON），逐案比對。
# HELPER 可用環境變數覆寫（teeth check 用）。
set -u
HELPER=${HELPER:-"$(cd "$(dirname "$0")/.." && pwd)/shell_cmd.py"}
command -v jq >/dev/null 2>&1 || { echo "FAIL 需要 jq"; exit 1; }
fail=0; n=0
t() { # name command expected-json（jq -c 格式）
  n=$((n + 1))
  got=$(printf '%s' "$2" | python3 "$HELPER" argv 2>/dev/null | jq -c .); rc=$?
  [ "$got" = "$3" ] || { echo "FAIL $1 got=$got want=$3"; fail=1; }
}

t simple 'git push origin main' '[["git","push","origin","main"]]'
t separators 'a b; c && d | e || f & g' '[["a","b"],["c"],["d"],["e"],["f"],["g"]]'
t newline $'a\nb' '[["a"],["b"]]'
t quotes "echo 'a b' \"c d\" e\\ f" '[["echo","a b","c d","e f"]]'
t assign 'FOO=1 BAR=2 npm publish' '[["npm","publish"]]'
t env_prefix 'env -i -u X FOO=1 npm publish' '[["npm","publish"]]'
t time_nohup 'time nohup npm publish' '[["npm","publish"]]'
t timeout 'timeout -s KILL 60 npm publish' '[["npm","publish"]]'
t xargs 'ls | xargs -n 1 -I {} npm publish' '[["ls"],["npm","publish"]]'
t command_exec 'command git x; exec git y' '[["git","x"],["git","y"]]'
t backslash '\git push' '[["git","push"]]'
t abs_path '/usr/bin/git push' '[["git","push"]]'
t split_quote 'n""pm publish' '[["npm","publish"]]'
t if_then 'if true; then npm publish; fi' '[["true"],["npm","publish"]]'
t while_do 'while x; do y; done' '[["x"],["y"]]'
t negate '! git push' '[["git","push"]]'
t brace '{ a; }' '[["a"]]'
t subshell '(a; b)' '[["a"],["b"]]'
t cmd_subst 'x=$(npm publish)' '[["npm","publish"]]'
t backtick 'x=`npm publish`' '[["npm","publish"]]'
t subst_arg 'echo $(git push --tags) y' '[["git","push","--tags"],["echo","$x","y"]]'
t subst_in_dq 'echo "a $(npm publish) b"' '[["npm","publish"],["echo","a $x b"]]'
t single_quote_no_subst "echo '\$(npm publish)'" '[["echo","$(npm publish)"]]'
t escaped_dq 'echo "a\"b"' '[["echo","a\"b"]]'
t bash_c 'bash -c "gh release create v1"' '[["bash","-c","gh release create v1"],["gh","release","create","v1"]]'
t sh_lc "sh -lc 'npm publish'" '[["sh","-lc","npm publish"],["npm","publish"]]'
t bash_opts_before_c 'bash -e -c "x y"' '[["bash","-e","-c","x y"],["x","y"]]'
t bash_script_not_c 'bash run.sh -c' '[["bash","run.sh","-c"]]'
t nested_bash_c "bash -c 'sh -c \"x y\"'" '[["bash","-c","sh -c \"x y\""],["sh","-c","x y"],["x","y"]]'
t eval_cmd 'eval "npm publish"' '[["eval","npm publish"],["npm","publish"]]'
t heredoc_skipped $'cat <<EOF\nnpm publish\nEOF\nls' '[["cat"],["ls"]]'
t heredoc_quoted_tag $'cat <<"EOT"\nnpm publish\nEOT\nls' '[["cat"],["ls"]]'
t heredoc_dash $'cat <<-X\n\tnpm publish\n\tX\nls' '[["cat"],["ls"]]'
t here_string 'cat <<< "npm publish"' '[["cat","<<<","npm publish"]]'
t comment 'ls # npm publish' '[["ls"]]'
t hash_in_word 'echo a#b' '[["echo","a#b"]]'
t line_continuation $'git \\\npush' '[["git","push"]]'
t empty '' '[]'
t only_prefix 'FOO=1' '[]'
t unterminated_quote 'echo "abc' '[["echo","abc"]]'
t unterminated_subst 'echo $(npm publish' '[["npm","publish"],["echo","$x"]]'

# 判定函式：release / gitadd 模式（無輸出代表放行）
r() { # name mode command want(deny|none)
  n=$((n + 1))
  out=$(printf '%s' "$3" | python3 "$HELPER" "$2" 2>/dev/null); rc=$?
  want_rc=0
  if [ "$4" = deny ]; then [ -n "$out" ] || { echo "FAIL $1 expected reason"; fail=1; }; else [ -z "$out" ] || { echo "FAIL $1 unexpected '$out'"; fail=1; }; fi
  [ $rc = $want_rc ] || { echo "FAIL $1 rc=$rc"; fail=1; }
}
r rel_deny release 'bash -c "npm publish"' deny
r rel_none release 'echo "npm publish"' none
r add_deny gitadd 'git add --all' deny
r add_none gitadd 'git add src/a.py' none
r add_all_path gitadd 'git add -A src/a.py' none
r add_all_long_path gitadd 'git add --all -- src docs' none
r add_all_mixed_dot gitadd 'git add -A src .' deny
r add_all_parent gitadd 'git add -A ..' deny
r add_all_star gitadd 'git add --all *' deny
r add_all_var gitadd 'git add -A "$DIR"' deny
r add_all_subst gitadd 'git add -A $(pwd)' deny
r add_update_path gitadd 'git add -u src' deny
r add_all_ai gitadd 'git add -A .ai/x' deny

# 錯誤處理：未知模式 exit 2
n=$((n + 1))
printf 'x' | python3 "$HELPER" bogus >/dev/null 2>&1; rc=$?
[ $rc = 2 ] || { echo "FAIL bogus_mode rc=$rc"; fail=1; }
# 深層遞迴不炸（超過深度上限就不再展開）
n=$((n + 1))
deep='npm publish'
for _ in 1 2 3 4 5 6 7 8 9 10; do deep="bash -c \"${deep//\"/\\\"}\""; done
printf '%s' "$deep" | python3 "$HELPER" argv >/dev/null 2>&1; rc=$?
[ $rc = 0 ] || { echo "FAIL deep_nesting rc=$rc"; fail=1; }
# release 模式：前綴縮寫與不透明執行（有原因印出，沒有則無輸出）
r() { # name expect(deny|none) command
  n=$((n + 1))
  got=$(printf '%s' "$3" | python3 "$HELPER" release 2>/dev/null)
  if [ "$2" = deny ]; then [ -n "$got" ] || { echo "FAIL $1 想擋卻放行"; fail=1; }
  else [ -z "$got" ] || { echo "FAIL $1 想放行卻擋: $got"; fail=1; }; fi
}
r rel_tag deny 'git push --tag'
r rel_ta deny 'git push --ta'
r rel_mir deny 'git push --mir origin'
r rel_refs_glob deny 'git push origin refs/tags/*'
r rel_follow_tags none 'git push --follow-tags'
r rel_one_tag none 'git push origin refs/tags/v1'
r rel_after_dd none 'git push origin -- --tags'
r rel_opaque_pipe deny 'echo "npm publish" | bash'
r rel_opaque_ssh deny 'ssh h "npm publish"'
r rel_commit_msg none 'git commit -m "npm publish | bash"'
r rel_find_exec_plain none 'find . -exec ls {} +'
# rm 模式：遞迴旗標、目標與 xargs 標記
m() { # name command expected-json
  n=$((n + 1))
  got=$(printf '%s' "$2" | python3 "$HELPER" rm 2>/dev/null | jq -c .)
  [ "$got" = "$3" ] || { echo "FAIL $1 got=$got want=$3"; fail=1; }
}
m rm_short 'rm -rf a b' '[{"rec":true,"xargs":false,"targets":["a","b"]}]'
m rm_long 'rm --recursive --force a' '[{"rec":true,"xargs":false,"targets":["a"]}]'
m rm_capital_split 'rm -r -R a' '[{"rec":true,"xargs":false,"targets":["a"]}]'
m rm_plain 'rm a' '[{"rec":false,"xargs":false,"targets":["a"]}]'
m rm_dashdash 'rm -- -r' '[{"rec":false,"xargs":false,"targets":["-r"]}]'
m rm_wrapped '/bin/rm -rf a; env rm -r b' '[{"rec":true,"xargs":false,"targets":["a"]},{"rec":true,"xargs":false,"targets":["b"]}]'
m rm_shell_c 'bash -c "rm -rf a"' '[{"rec":true,"xargs":false,"targets":["a"]}]'
m rm_xargs 'ls | xargs rm -rf' '[{"rec":true,"xargs":true,"targets":[]}]'
m rm_string_only 'echo "rm -rf a"' '[]'
# 病態輸入：2500 個 "\ "，解析與比對要在 3000 毫秒內
ms() { python3 -c 'import time;print(int(time.time()*1000))'; }
for m in release gitadd argv rm; do
  n=$((n + 1)); s0=$(ms)
  printf 'echo %s' "$(printf '\\ %.0s' $(seq 2500))" | python3 "$HELPER" $m >/dev/null 2>&1
  el=$(($(ms) - s0)); [ "$el" -lt 3000 ] || { echo "FAIL pathological_py $m 耗時 ${el} 毫秒"; fail=1; }
done
[ $fail = 0 ] && echo "all passed ($n cases)"; exit $fail
