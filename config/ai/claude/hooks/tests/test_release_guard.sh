#!/usr/bin/env bash
# release-guard.sh 的回歸測試：發版指令回 deny，其餘無輸出。指令只以 JSON 字串餵給 hook，不會被執行。
# HOOK 可用環境變數覆寫（teeth check 用）。
set -u
HOOK=${HOOK:-"$(cd "$(dirname "$0")/.." && pwd)/release-guard.sh"}
command -v jq >/dev/null 2>&1 || { echo "FAIL 需要 jq"; exit 1; }
fail=0; n=0
# 沒有 python3 的 PATH：只放 jq、bash 與基本工具的 symlink
NOPY=$(mktemp -d); trap 'rm -rf "$NOPY"' EXIT
for b in jq bash cat sed tr awk grep printf; do p=$(command -v "$b" 2>/dev/null) && [ -x "$p" ] && ln -s "$p" "$NOPY/$b"; done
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
  if [ "$2" = none ]; then [ -z "$out" ] && ok=1; else [ "$dec" = "$2" ] && printf '%s' "$text" | grep -q 'release guard' && ok=1; fi
  [ $rc = 0 ] || ok=0
  [ $ok = 1 ] || { echo "FAIL $1 expect=$2 rc=$rc dec=$dec out=$out"; fail=1; }
}

# --- 被攔 ---
run gh_release deny 'gh release create v1.0.0 --notes x'
run npm_publish deny 'npm publish'
run pnpm_publish deny 'cd pkg && pnpm publish --access public'
run bun_publish deny 'bun publish'
run cargo_publish deny 'cargo publish --dry-run'
run twine_upload deny 'twine upload dist/*'
run push_tags deny 'git push --tags'
run push_origin_tags deny 'git push origin --tags'
run push_C_tags deny 'git -C repo push origin main --tags'
run after_semicolon deny 'echo a; npm publish'
run multiline deny $'cd pkg\nnpm publish'

# --- 放行 ---
run npm_install none 'npm install'
run gh_release_list none 'gh release list'
run gh_release_view none 'gh release view v1'
run plain_push none 'git push origin main'
run tag_local none 'git tag v1.0.0'
run commit_mentions none 'git commit -m "docs: npm publish 流程與 gh release create"'
run echo_quoted none 'echo "run npm publish later"'
run heredoc_body none $'cat > notes.md <<\'EOF\'\nnpm publish\ngit push --tags\nEOF'
run cargo_build none 'cargo build --release'
run empty none ''

# --- 繞過修補（verifier 實測）---
run bp_bash_c deny 'bash -c "gh release create v1"'
run bp_sh_c deny 'sh -c "git push --tags"'
run bp_zsh_lc deny "zsh -lc 'npm publish'"
run bp_nested_bash_c deny "bash -c 'sh -c \"npm publish\"'"
run bp_eval deny 'eval "npm publish"'
run bp_env_assign deny 'env FOO=1 npm publish'
run bp_assign deny 'FOO=1 npm publish'
run bp_env_flag deny 'env -i FOO=1 npm publish'
run bp_backslash_git deny '\git push --tags'
run bp_command deny 'command git push --tags'
run bp_abs_git deny '/usr/bin/git push --tags'
run bp_no_pager deny 'git --no-pager push --tags'
run bp_git_c_opt deny 'git -c push.default=simple push origin --tags'
run bp_xargs deny 'echo x | xargs npm publish'
run bp_xargs_flags deny 'ls | xargs -n 1 npm publish'
run bp_time deny 'time npm publish'
run bp_nohup deny 'nohup npm publish'
run bp_timeout deny 'timeout 60 npm publish'
run bp_if_then deny 'if true; then npm publish; fi'
run bp_while_do deny 'while true; do npm publish; done'
run bp_subst deny 'x=$(npm publish)'
run bp_backtick deny 'x=`npm publish`'
run bp_subst_in_dq deny 'echo "$(npm publish)"'
run bp_subshell deny '(npm publish)'
run bp_brace deny '{ npm publish; }'
run bp_yarn deny 'yarn publish'
run bp_yarn_npm deny 'yarn npm publish'
run bp_pnpm_r deny 'pnpm -r publish'
run bp_mirror deny 'git push --mirror'
run bp_mirror_remote deny 'git push --mirror origin'
run bp_quoted_head deny '"npm" publish'
run bp_split_quote deny 'n""pm publish'
run bp_gh_api_X deny 'gh api repos/o/r/releases -X POST'
run bp_gh_api_method deny 'gh api repos/o/r/releases --method POST'
run bp_gh_api_method_eq deny 'gh api --method=POST repos/o/r/releases'
run bp_gh_api_XPOST deny 'gh api -XPOST repos/o/r/releases'
run bp_gh_api_lower deny 'gh api repos/o/r/releases -X post'
run bp_gh_api_field deny 'gh api repos/o/r/releases -f tag_name=v1'
run bp_gh_api_after_fi deny 'gh api repos/o/r/releases -X POST -f tag_name=v1'
run bp_gh_release_flag_first deny 'gh release --repo o/r create v1'
run bp_after_heredoc deny $'cat <<EOF\nhello\nEOF\nnpm publish'
run bp_twine_abs deny '/usr/local/bin/twine upload dist/*'
run bp_no_python deny_nopy 'npm publish'

# --- 仍須放行 ---
run ok_gh_api_get none 'gh api repos/o/r/releases'
run ok_gh_api_get_X none 'gh api repos/o/r/releases -X GET'
run ok_gh_api_latest none 'gh api repos/o/r/releases/latest'
run ok_gh_api_other_post none 'gh api repos/o/r/issues -X POST'
run ok_follow_tags none 'git push --follow-tags'
run ok_follow_tags_origin none 'git push origin --follow-tags'
run ok_commit_publish_msg none 'git commit -m "docs: npm publish step"'
run ok_commit_bash_c_msg none "git commit -m \"bash -c 'npm publish'\""
run ok_echo_publish none 'echo "npm publish"'
run ok_echo_bare none 'echo npm publish'
run ok_comment none 'ls # npm publish'
run ok_grep_publish none 'grep -rn "npm publish" docs'
run ok_cat_heredoc_bash_c none $'cat <<EOF\nbash -c "npm publish"\nEOF'
run ok_npm_view none 'npm view left-pad version'
run ok_npm_run_build none 'npm run build'
run ok_yarn_install none 'yarn install'
run ok_git_push_tag_one none 'git push origin v1.0.0'
run ok_git_tag_list none 'git tag --list'
run ok_gh_release_view none 'gh release view v1'
run ok_bash_c_harmless none 'bash -c "echo hi"'
run ok_git_log_tags none 'git log --tags'

# --- git push 縮寫與 tag 寫法（git 接受唯一前綴）---
run pf_tag deny 'git push --tag'
run pf_ta deny 'git push --ta origin'
run pf_origin_tag deny 'git push origin --tag'
run pf_mir deny 'git push origin --mir'
run pf_mirro deny 'git push origin --mirro'
run pf_m deny 'git push --m origin'
run pf_refs_tags_glob deny "git push origin 'refs/tags/*'"
run pf_refs_tags_glob_plus deny 'git push origin +refs/tags/*:refs/tags/*'
run pf_ok_refs_tag_one none 'git push origin refs/tags/v1'
run pf_ok_tag_word none 'git push origin tag v1'
run pf_ok_thin none 'git push --thin origin main'
run pf_ok_commit_message_flag none 'git commit --message "x"'

# --- 不透明執行：包在看不到內文的執行器裡又出現發版關鍵字 ---
run op_pipe_bash deny 'echo "npm publish" | bash'
run op_pipe_sh_s deny 'echo "twine upload dist/*" | sh -s'
run op_pipe_sudo_zsh deny 'printf "gh release create v1" | sudo zsh'
run op_pipe_busybox deny 'echo "cargo publish" | busybox sh'
run op_pipe_dash deny 'echo "git push --tags" | dash'
run op_heredoc_bash deny $'bash <<EOF\nnpm publish\nEOF'
run op_herestring_sh deny 'sh <<< "pnpm publish"'
run op_procsub deny 'bash <(echo yarn publish)'
run op_source_procsub deny 'source <(echo bun publish)'
run op_python_c deny "python3 -c 'import os; os.system(\"npm publish\")'"
run op_node_e deny "node -e \"require('child_process').execSync('npm publish')\""
run op_ruby_e deny "ruby -e 'system(%q(npm publish))'"
run op_perl_e deny "perl -e 'system(\"cargo publish\")'"
run op_ssh deny "ssh host 'npm publish'"
run op_npx deny 'npx some-tool -- npm publish'
run op_npm_exec deny 'npm exec -- npm publish'
run op_bunx deny 'bunx x && cargo publish'
run op_find_exec deny 'find . -name package.json -exec npm publish ;'
run op_env_S deny 'env -S "npm publish"'
run op_base64_sh deny 'echo bnBtIHB1Ymxpc2g= | base64 -d | sh'
run op_bash_c_inner_ssh deny "bash -c \"ssh host 'gh release create v1'\""
# 沒有關鍵字、或執行器不在指令位置時放行
run op_ok_pipe_bash_no_kw none 'curl -s https://example.com/install.sh | bash'
run op_ok_ssh_no_kw none 'ssh host uptime'
run op_ok_python_c_no_kw none "python3 -c 'print(1)'"
run op_ok_python_script_args none 'python3 script.py -c "npm publish"'
run op_ok_quoted_pipe_bash none 'echo "x | bash npm publish"'
run op_ok_sh_filename_heredoc none $'cat > deploy.sh <<EOF\nnpm publish\nEOF'
run op_ok_commit_msg_with_exec_words none 'git commit -m "docs: ssh host; python -c; npm publish"'
run op_ok_grep_publish none 'grep publish package.json'

# --- 病態輸入計時（slow = 超過 2 秒算失敗）---
slow() { # name command
  n=$((n + 1))
  local s=$SECONDS
  printf '%s' "$2" | jq -Rs '{tool_input:{command:.}}' | bash "$HOOK" >/dev/null 2>&1
  [ $((SECONDS - s)) -lt 2 ] || { echo "FAIL $1 耗時 $((SECONDS - s)) 秒"; fail=1; }
}
slow t_backslash_space "echo $(printf '\\ %.0s' $(seq 2500))"
slow t_publish_backslash "npm publish $(printf '\\ %.0s' $(seq 2500))"
slow t_npm_repeat "$(printf 'npm %.0s' $(seq 3000))"
slow t_quotes "echo $(printf "'a' %.0s" $(seq 2500))"

[ $fail = 0 ] && echo "all passed ($n cases)"; exit $fail
