#!/usr/bin/env bash
# mutation_gate.sh 的回歸測試：假 repo 內，測試有牙的 hook 回報 OK，測試沒牙的 hook 回報 FAIL 並 exit 1，
# 且工作區的 hook 檔不被改動。相容 bash 3.2。
set -u
GATE="$(cd "$(dirname "$0")" && pwd)/mutation_gate.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
H=config/ai/claude/hooks
mk() { # 建假 repo：hook 本體 deny 時輸出 deny；test 檢查輸出
  rm -rf "$T/r"; mkdir -p "$T/r/$H/tests" "$T/r/config/ai/rules"
  printf '#!/usr/bin/env bash\necho deny\n' > "$T/r/$H/good.sh"
  printf '#!/usr/bin/env bash\nHOOK=${HOOK:-"$(cd "$(dirname "$0")/.." && pwd)/good.sh"}\n[ "$(bash "$HOOK")" = deny ]\n' > "$T/r/$H/tests/test_good.sh"
  printf '#!/usr/bin/env bash\necho deny\n' > "$T/r/$H/weak.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$T/r/$H/tests/test_weak.sh"
  cat > "$T/r/config/ai/rules/registry.json" <<EOJ
{"text_budget_bytes":1,"rules":[],"hooks":[
{"id":"HK-001","path":"$H/good.sh","layer":"block","test":"$H/tests/test_good.sh"},
{"id":"HK-002","path":"$H/weak.sh","layer":"$1","test":"$H/tests/test_weak.sh"}]}
EOJ
}
mk reminder
out=$(bash "$GATE" --root "$T/r" 2>&1); rc=$?
[ $rc = 0 ] && printf '%s' "$out" | grep -q 'OK   good.sh' || { echo "FAIL green: rc=$rc $out"; fail=1; }
[ "$(bash "$T/r/$H/good.sh")" = deny ] || { echo "FAIL 真實 hook 被改動"; fail=1; }
mk block
out=$(bash "$GATE" --root "$T/r" 2>&1); rc=$?
[ $rc = 1 ] && printf '%s' "$out" | grep -q 'FAIL weak.sh' && printf '%s' "$out" | grep -q 'OK   good.sh' || { echo "FAIL toothless: rc=$rc $out"; fail=1; }
[ "$(bash "$T/r/$H/weak.sh")" = deny ] || { echo "FAIL weak.sh 被改動"; fail=1; }
[ $fail = 0 ] && echo "all mutation_gate checks passed"
exit $fail
