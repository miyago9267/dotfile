#!/usr/bin/env bash
# mutation_gate.sh 的回歸測試：假 repo 內，測試有牙的 hook 回報 OK，測試沒牙的 hook 回報 FAIL 並 exit 1，
# 且工作區的 hook 檔不被改動；平行執行時結果順序固定，工作異常終止算 FAIL。相容 bash 3.2。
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

# 平行：登記順序是 slow、weak、fast，slow 最晚結束，輸出仍照登記順序，且與單工逐行相同
reg() { # 名稱...：重寫 registry，全部登記為 block
  local x sep=
  { printf '{"hooks":['
    for x in "$@"; do
      printf '%s{"path":"%s/%s.sh","layer":"block","test":"%s/tests/test_%s.sh"}' "$sep" "$H" "$x" "$H" "$x"; sep=,
    done
    printf ']}\n'; } > "$T/r/config/ai/rules/registry.json"
}
sed 's/good\.sh/fast.sh/' "$T/r/$H/tests/test_good.sh" > "$T/r/$H/tests/test_fast.sh"
{ echo 'sleep 1'; sed 's/good\.sh/slow.sh/' "$T/r/$H/tests/test_good.sh"; } > "$T/r/$H/tests/test_slow.sh"
cp "$T/r/$H/good.sh" "$T/r/$H/fast.sh"; cp "$T/r/$H/good.sh" "$T/r/$H/slow.sh"
reg slow weak fast
out=$(MUTATION_GATE_JOBS=3 bash "$GATE" --root "$T/r" 2>&1); rc=$?
order=$(printf '%s\n' "$out" | sed -n 's/^OK *\([a-z]*\)\.sh.*/OK \1/p; s/^FAIL *\([a-z]*\)\.sh.*/FAIL \1/p' | tr '\n' ' ')
[ $rc = 1 ] && [ "$order" = 'OK slow FAIL weak OK fast ' ] || { echo "FAIL order: rc=$rc [$order] $out"; fail=1; }
serial=$(MUTATION_GATE_JOBS=1 bash "$GATE" --root "$T/r" 2>&1)
[ "$out" = "$serial" ] || { echo "FAIL 平行與單工輸出不同：$serial"; fail=1; }

# 真的有平行：兩支測試互等對方的記號，單工時等不到就會紅
for x in a b; do
  y=b; [ $x = b ] && y=a
  cp "$T/r/$H/good.sh" "$T/r/$H/$x.sh"
  cat > "$T/r/$H/tests/test_$x.sh" <<EOT
[ "\$(bash "\$(dirname "\$0")/../$x.sh")" = deny ] || exit 1
: > "$T/meet.$x"
for i in \$(seq 1 100); do [ -e "$T/meet.$y" ] && exit 0; sleep 0.1; done
exit 1
EOT
done
reg a b
out=$(MUTATION_GATE_JOBS=2 bash "$GATE" --root "$T/r" 2>&1); rc=$?
[ $rc = 0 ] || { echo "FAIL 沒有平行執行: rc=$rc $out"; fail=1; }

# 工作異常終止（沒留下結果）與缺檔都算 FAIL，其他 hook 照常完成；單工時也不能卡住
echo 'kill -9 $PPID' > "$T/r/$H/tests/test_crash.sh"; cp "$T/r/$H/good.sh" "$T/r/$H/crash.sh"
reg crash gone good
for j in 1 3; do
  out=$(MUTATION_GATE_JOBS=$j bash "$GATE" --root "$T/r" 2>&1); rc=$?
  [ $rc = 1 ] && printf '%s' "$out" | grep -q '^FAIL crash.sh' && printf '%s' "$out" | grep -q '^FAIL gone.sh' \
    && printf '%s' "$out" | grep -q '^OK   good.sh' || { echo "FAIL crash jobs=$j: rc=$rc $out"; fail=1; }
done

bash "$GATE" --root "$T/r" --only no-such >/dev/null 2>&1; rc=$?
[ $rc = 1 ] || { echo "FAIL 沒有符合的 hook 要 exit 1: rc=$rc"; fail=1; }
MUTATION_GATE_JOBS=0 bash "$GATE" --root "$T/r" >/dev/null 2>&1; rc=$?
[ $rc = 2 ] || { echo "FAIL 平行數不合法要 exit 2: rc=$rc"; fail=1; }

[ $fail = 0 ] && echo "all mutation_gate checks passed"
exit $fail
