#!/usr/bin/env bash
# script/git-hooks/pre-commit 的回歸測試。在暫存 git repo 內操作，測試指令以
# DOTFILE_HOOK_CLAUDE_CMD / DOTFILE_HOOK_SECRET_CMD 換成 stub（只寫 marker 檔），
# 不會跑真正耗時的整套測試。HOOK 可用環境變數覆寫（teeth check：換成永遠 exit 0
# 的空殼時本測試必須失敗）。
# shellcheck disable=SC2016,SC2034  # 條件字串交給 eval 展開；rc 由 eval 內的條件讀取
set -u
HOOK=${HOOK:-"$(cd "$(dirname "$0")/.." && pwd)/pre-commit"}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
R="$T/repo"; MARK="$T/marks"
fail=0; n=0

git init -q "$R"
git -C "$R" config user.email t@example.invalid
git -C "$R" config user.name t
: > "$MARK"

# stub：記下被呼叫，依 FAKE_RC 決定成敗
cat > "$T/stub" <<'EOF2'
#!/bin/bash
echo "$1" >> "$MARKS"
exit "${FAKE_RC:-0}"
EOF2
chmod +x "$T/stub"
export MARKS="$MARK"
export DOTFILE_HOOK_CLAUDE_CMD="$T/stub claude"
export DOTFILE_HOOK_SECRET_CMD="$T/stub secret"
# 預設把稽核與 mutation gate 換成不留 marker 的 true；專屬案例再換成 stub
export DOTFILE_HOOK_AUDIT_CMD=true DOTFILE_HOOK_MUTATION_CMD=true
unset DOTFILE_SKIP_TESTS

check() {
  local name=$1 c; shift; n=$((n + 1))
  for c in "$@"; do
    eval "$c" || { echo "FAIL $name: $c"; fail=1; return; }
  done
}
# stage <path> [內容]：寫檔並 git add
stage() { mkdir -p "$R/$(dirname "$1")"; printf '%s\n' "${2:-x$RANDOM}" > "$R/$1"; git -C "$R" add "$1"; }
# run_hook：在暫存 repo 內執行 hook；重置 marker 並清掉已 stage 的檔案
run_hook() { : > "$MARK"; (cd "$R" && bash "$HOOK") > "$T/out" 2> "$T/err"; rc=$?; }
reset() { git -C "$R" rm -rq --cached . 2> /dev/null; /bin/rm -rf "${R:?}"/*; }

# 1. 無關 commit 放行且不跑測試
stage README.md; run_hook
check unrelated_passes '[ $rc = 0 ]' "[ ! -s '$MARK' ]"
reset

# 2. 相關路徑觸發對應測試
stage config/ai/claude/hooks/foo.sh; run_hook
check claude_hooks_trigger '[ $rc = 0 ]' "[ \"\$(cat '$MARK')\" = claude ]"
reset
stage config/ai/shared/jev/x.py; run_hook
check jev_triggers_claude '[ $rc = 0 ]' "[ \"\$(cat '$MARK')\" = claude ]"
reset
stage script/utils/agent-secret2; run_hook
check agent_secret_trigger '[ $rc = 0 ]' "[ \"\$(cat '$MARK')\" = secret ]"
reset
stage script/utils/tests/test_agent_secret.sh; run_hook
check utils_tests_trigger '[ $rc = 0 ]' "[ \"\$(cat '$MARK')\" = secret ]"
reset
stage config/ai/claude/hooks/a.sh; stage script/utils/agent-secret; run_hook
check both_suites '[ $rc = 0 ]' "[ \"\$(sort '$MARK' | tr '\n' ' ')\" = 'claude secret ' ]"
reset

# 3. 測試失敗會擋，並印出哪一支與手動重跑方式
stage config/ai/claude/hooks/foo.sh; FAKE_RC=1 run_hook
check failure_blocks '[ $rc = 1 ]' "grep -q 'FAIL claude hooks' '$T/err'" \
  "grep -q '手動重跑' '$T/err'" "grep -q 'run-all.sh\|stub' '$T/err'"
reset
stage script/utils/agent-secret; FAKE_RC=1 run_hook
check secret_failure_blocks '[ $rc = 1 ]' "grep -q 'FAIL agent-secret' '$T/err'"
reset

# 4. 逃生門：必須帶理由；值為 1 擋下；有理由放行、不跑測試、印一行提醒，並寫 .ai/skip-log
stage config/ai/claude/hooks/foo.sh
: > "$MARK"; (cd "$R" && FAKE_RC=1 DOTFILE_SKIP_TESTS=1 bash "$HOOK") > "$T/out" 2> "$T/err"; rc=$?
check skip_env_one_blocks '[ $rc = 1 ]' "[ ! -s '$MARK' ]" "grep -q '沒有理由' '$T/err'" "[ ! -e '$R/.ai/skip-log' ]"
: > "$MARK"; (cd "$R" && FAKE_RC=1 DOTFILE_SKIP_TESTS="hook 測試壞了 先 commit" bash "$HOOK") > "$T/out" 2> "$T/err"; rc=$?
check skip_env_reason '[ $rc = 0 ]' "[ ! -s '$MARK' ]" "[ \"\$(wc -l < '$T/err' | tr -d ' ')\" = 1 ]" \
  "grep -q DOTFILE_SKIP_TESTS '$T/err'" "grep -q 'HEAD=none hook 測試壞了 先 commit' '$R/.ai/skip-log'" \
  "grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2} HEAD=' '$R/.ai/skip-log'"
/bin/rm -rf "$R/.ai"
# 4a. 理由裡的控制字元（\r、\t、ESC、DEL）全換成空白，log 只有一行且不含控制字元
: > "$MARK"
(cd "$R" && DOTFILE_SKIP_TESTS=$'a\rb\tc\033[31mred\033[0m\x7fd\ne' bash "$HOOK") > "$T/out" 2> "$T/err"; rc=$?
check skip_reason_control_chars '[ $rc = 0 ]' "[ \"\$(wc -l < '$R/.ai/skip-log' | tr -d ' ')\" = 1 ]" \
  "! grep -q '[[:cntrl:]]' '$R/.ai/skip-log'" "grep -q 'a b c \[31mred \[0m d e\$' '$R/.ai/skip-log'"
reset
/bin/rm -rf "$R/.ai"

# 4b. rules audit / mutation gate 觸發
export DOTFILE_HOOK_AUDIT_CMD="$T/stub audit" DOTFILE_HOOK_MUTATION_CMD="$T/stub mutation"
stage config/ai/AGENTS.md; run_hook
check audit_on_config_ai '[ $rc = 0 ]' "[ \"\$(cat '$MARK')\" = audit ]"
reset
stage config/ai/claude/hooks/foo.sh; run_hook
check mutation_on_hooks '[ $rc = 0 ]' "[ \"\$(sort '$MARK' | tr '\n' ' ')\" = 'audit claude mutation ' ]"
reset
stage config/ai/shared/jev/x.py; run_hook
check jev_no_mutation '[ $rc = 0 ]' "[ \"\$(sort '$MARK' | tr '\n' ' ')\" = 'audit claude ' ]"
reset
stage config/ai/AGENTS.md; FAKE_RC=1 run_hook
check audit_failure_blocks '[ $rc = 1 ]' "grep -q 'FAIL rules audit' '$T/err'"
reset
stage README.md; run_hook
check audit_not_for_unrelated '[ $rc = 0 ]' "[ ! -s '$MARK' ]"
reset
export DOTFILE_HOOK_AUDIT_CMD=true DOTFILE_HOOK_MUTATION_CMD=true

# 4c. 預設稽核指令讀 index：registry 只在工作區、沒 stage 時必須擋下
unset DOTFILE_HOOK_AUDIT_CMD
mkdir -p "$R/config/ai/rules"; echo '{}' > "$R/config/ai/rules/registry.json"
stage config/ai/AGENTS.md; run_hook
check audit_reads_index '[ $rc = 1 ]' "grep -q '找不到 config/ai/rules/registry.json' '$T/err'"
reset
/bin/rm -rf "$R/config/ai/rules"
export DOTFILE_HOOK_AUDIT_CMD=true

# 5. settings.json：壞掉擋、合法放行（不呼叫任何測試）
stage config/ai/claude/settings.json '{ not json'; run_hook
check bad_json_blocks '[ $rc = 1 ]' "grep -q 'settings.json' '$T/err'" "[ ! -s '$MARK' ]"
reset
stage config/ai/claude/settings.json '{"a": 1}'; run_hook
check good_json_passes '[ $rc = 0 ]' "[ ! -s '$MARK' ]"
reset

# 5a. 快速檢查（寫死路徑、audit、settings.json）全部跑完再一起擋，耗時的測試不跑
export DOTFILE_HOOK_AUDIT_CMD="$T/stub audit" DOTFILE_HOOK_MUTATION_CMD="$T/stub mutation"
stage config/ai/claude/hooks/foo.sh 'path /Users/someone/x'; stage script/utils/agent-secret
stage config/ai/claude/settings.json '{ not json'; FAKE_RC=1 run_hook
check fast_checks_first '[ $rc = 1 ]' "[ \"\$(cat '$MARK')\" = audit ]" "grep -q '寫死的機器路徑' '$T/err'" \
  "grep -q 'FAIL rules audit' '$T/err'" "grep -q 'FAIL settings.json' '$T/err'"
reset

# 5b. run-all 失敗時略過 mutation gate 並說明，agent-secret 照跑
stage config/ai/claude/hooks/foo.sh; stage script/utils/agent-secret
export DOTFILE_HOOK_AUDIT_CMD=true; FAKE_RC=1 run_hook
check claude_failure_skips_mutation '[ $rc = 1 ]' "[ \"\$(sort '$MARK' | tr '\n' ' ')\" = 'claude secret ' ]" \
  "grep -q '略過 mutation gate' '$T/err'"
reset
export DOTFILE_HOOK_MUTATION_CMD=true

# 6. 缺 jq 時放行並提示（PATH 只含 git 與基本工具，不含 jq）
# 用 wrapper 而非 symlink：Git Bash 的 ln 會複製 exe，離開原目錄就載不到 DLL
mkdir -p "$T/nojq"
for b in git bash cat sed tail head tr sort wc dirname mkdir; do
  p=$(command -v "$b") && printf '#!/bin/sh\nexec "%s" "$@"\n' "$p" > "$T/nojq/$b" && chmod +x "$T/nojq/$b"
done
stage config/ai/claude/settings.json '{ not json'
: > "$MARK"; (cd "$R" && PATH="$T/nojq" /bin/bash "$HOOK") > "$T/out" 2> "$T/err"; rc=$?
check missing_jq_allows '[ $rc = 0 ]' "grep -q '缺 jq' '$T/err'"
reset

# 6a. python3 存在但跑不起來（Windows Store 假捷徑）時，無關的提交照樣放行
mkdir -p "$T/stubpy"
printf '#!/bin/sh\necho "Python was not found" >&2\nexit 49\n' > "$T/stubpy/python3"; chmod +x "$T/stubpy/python3"
stage notes.txt 'hello'
: > "$MARK"; (cd "$R" && PATH="$T/stubpy:$PATH" /bin/bash "$HOOK") > "$T/out" 2> "$T/err"; rc=$?
check stub_python_allows '[ $rc = 0 ]' "[ ! -s '$MARK' ]"
reset

# 6b. 寫死的機器路徑：staged 內容有 home 絕對路徑或絕對目標的 symlink 就擋下，不跑其他測試
stage notes.txt 'path /Users/someone/x'; run_hook
check hardcoded_path_blocks '[ $rc = 1 ]' "grep -q 'notes.txt:1' '$T/err'" "grep -q '寫死的機器路徑' '$T/err'" "[ ! -s '$MARK' ]"
reset
# 直接寫進 index（mode 120000）：Windows 上 ln -s 指向不存在的目標會失敗；hook 只看 staged 內容
blob=$(printf %s /home/someone/target | git -C "$R" hash-object -w --stdin)
git -C "$R" update-index --add --cacheinfo "120000,$blob,abs-link"; run_hook
check absolute_symlink_blocks '[ $rc = 1 ]' "grep -q 'abs-link: symlink' '$T/err'"
reset
stage notes.txt 'path ~/x and $HOME/y'; run_hook
check portable_path_passes '[ $rc = 0 ]'
reset

# 7. 整合：真的用 core.hooksPath 讓 git commit 呼叫 hook
git -C "$R" config core.hooksPath "$(dirname "$HOOK")"
stage README.md; : > "$MARK"
git -C "$R" commit -qm unrelated > "$T/out" 2> "$T/err"; rc=$?
check commit_unrelated '[ $rc = 0 ]' "[ ! -s '$MARK' ]"
stage config/ai/claude/hooks/foo.sh; : > "$MARK"
git -C "$R" commit -qm relevant > "$T/out" 2> "$T/err"; rc=$?
check commit_runs_hook '[ $rc = 0 ]' "[ \"\$(cat '$MARK')\" = claude ]"
stage config/ai/claude/hooks/bar.sh; : > "$MARK"
FAKE_RC=1 git -C "$R" commit -qm blocked > "$T/out" 2> "$T/err"; rc=$?
check commit_blocked '[ $rc != 0 ]' "[ \"\$(git -C '$R' log --oneline | wc -l | tr -d ' ')\" = 2 ]"
: > "$MARK"
FAKE_RC=1 DOTFILE_SKIP_TESTS="測試用理由" git -C "$R" commit -qm skipped > "$T/out" 2> "$T/err"; rc=$?
check commit_skip '[ $rc = 0 ]' "[ \"\$(git -C '$R' log --oneline | wc -l | tr -d ' ')\" = 3 ]"

# 8. 競態：hook 結束後、git 寫 tree 前有人 git add，post-commit 要警告（不改提交）
mkdir -p "$T/race"
printf '#!/bin/bash\nbash "%s" "$@"; rc=$?\ngit add race.txt 2>/dev/null\nexit $rc\n' "$HOOK" > "$T/race/pre-commit"
cp "$(dirname "$HOOK")/post-commit" "$T/race/post-commit"; chmod +x "$T/race/pre-commit" "$T/race/post-commit"
git -C "$R" config core.hooksPath "$T/race"
echo late > "$R/race.txt"; stage mine.txt
git -C "$R" commit -qm racing > "$T/out" 2> "$T/err"; rc=$?
check race_warns '[ $rc = 0 ]' "grep -q '警告' '$T/err'" "grep -q 'race.txt' '$T/err'" \
  "git -C '$R' show --stat --format= HEAD | grep -q race.txt"
echo none > "$R/quiet.txt"; git -C "$R" add quiet.txt
git -C "$R" commit -qm calm > "$T/out" 2> "$T/err"; rc=$?
check no_race_silent '[ $rc = 0 ]' "! grep -q '警告' '$T/err'"

[ $fail = 0 ] && echo "all $n checks passed"
exit $fail
