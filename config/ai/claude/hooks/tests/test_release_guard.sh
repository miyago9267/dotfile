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

[ $fail = 0 ] && echo "all passed ($n cases)"; exit $fail
