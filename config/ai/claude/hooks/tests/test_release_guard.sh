#!/usr/bin/env bash
# release-guard.sh 的回歸測試：發版指令回 deny，其餘無輸出。指令只以 JSON 字串餵給 hook，不會被執行。
# HOOK 可用環境變數覆寫（teeth check 用）。
set -u
HOOK=${HOOK:-"$(cd "$(dirname "$0")/.." && pwd)/release-guard.sh"}
command -v jq >/dev/null 2>&1 || { echo "FAIL 需要 jq"; exit 1; }
fail=0; n=0
run() { # name expect(deny|none) command
  n=$((n + 1))
  out=$(printf '%s' "$3" | jq -Rs '{tool_input:{command:.}}' | bash "$HOOK" 2>/dev/null); rc=$?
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
[ $fail = 0 ] && echo "all passed ($n cases)"; exit $fail
