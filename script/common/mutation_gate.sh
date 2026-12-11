#!/usr/bin/env bash
# mutation_gate：證明 layer=block 的 hook 真的有測試守著。
# 對 registry.json 每個 layer=block 的 hook：在暫存複本把 hook 換成空殼（.sh 變 exit 0、.py 變
# sys.exit(0)），跑它登記的測試，測試必須變紅；空殼下測試仍綠就回報該 hook 並 exit 1。
# 只動暫存目錄裡的複本，不碰工作區的 hook 檔。複本保留 hook 與測試所在目錄的相對結構，
# 所以靠相對路徑定位 hook 的測試（HOOK=${HOOK:-.../xxx}）會測到空殼。
#
# 用法：mutation_gate.sh [--root DIR] [--only 檔名子字串]
# 相容 bash 3.2；需要 python3（讀 registry）。
set -u

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
ONLY=
while [ $# -gt 0 ]; do
  case "$1" in
    --root) ROOT=$2; shift 2 ;;
    --only) ONLY=$2; shift 2 ;;
    *) echo "用法：mutation_gate.sh [--root DIR] [--only 名稱]" >&2; exit 2 ;;
  esac
done
ROOT=$(cd "$ROOT" && pwd) || exit 2
REG="$ROOT/config/ai/rules/registry.json"
[ -f "$REG" ] || { echo "[mutation-gate] 找不到 $REG，請先建立 registry。" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "[mutation-gate] 需要 python3。" >&2; exit 2; }

pairs=$(python3 -I -c '
import json, sys
for h in json.load(open(sys.argv[1])).get("hooks", []):
    if h.get("layer") == "block":
        print("%s\t%s" % (h.get("path", ""), h.get("test") or ""))
' "$REG") || { echo "[mutation-gate] registry 解析失敗。" >&2; exit 2; }

WORK=$(mktemp -d) || exit 2
trap 'rm -rf "$WORK"' EXIT
fail=0; n=0; summary=

while IFS="$(printf '\t')" read -r hook test; do
  [ -n "$hook" ] || continue
  case "$hook" in *"$ONLY"*) ;; *) continue ;; esac
  name=$(basename "$hook"); n=$((n + 1))
  if [ -z "$test" ] || [ ! -f "${ROOT}/${test}" ] || [ ! -f "$ROOT/$hook" ]; then
    fail=1; summary="$summary
FAIL ${name}：hook 或 test 檔不存在（registry 的 path/test 要指向真實檔案）"
    continue
  fi
  copy="$WORK/$n"; mkdir -p "$copy/$(dirname "$hook")" "$copy/$(dirname "$test")"
  cp -R "$ROOT/$(dirname "$hook")/." "$copy/$(dirname "$hook")/"
  cp -R "$ROOT/$(dirname "$test")/." "$copy/$(dirname "$test")/"

  # 基準：複本未改動時測試必須是綠的，否則紅燈不能證明什麼
  if ! env -u HOOK bash "$copy/$test" >"$WORK/base.out" 2>&1; then
    fail=1; summary="$summary
FAIL ${name}：未改動的測試本身就是紅的（${test}），無法驗證；先修測試。"
    continue
  fi

  case "$name" in
    *.py) printf 'import sys\nsys.exit(0)\n' > "$copy/$hook" ;;
    *) printf '#!/usr/bin/env bash\nexit 0\n' > "$copy/$hook" ;;
  esac
  if env -u HOOK bash "$copy/$test" >"$WORK/mut.out" 2>&1; then
    fail=1; summary="$summary
FAIL ${name}：換成空殼後 ${test} 仍是綠的。修法：補上讓空殼變紅的 deny 案例，或把 layer 降為 reminder / judgment。"
  else
    summary="$summary
OK   ${name}：空殼時 $(basename "$test") 變紅"
  fi
done <<EOF
$pairs
EOF

printf '%s\n' "$summary" | sed '1{/^$/d;}'
if [ "$n" = 0 ]; then echo "[mutation-gate] 沒有符合的 block hook。" >&2; exit 1; fi
if [ "$fail" = 0 ]; then echo "[mutation-gate] 全部 $n 個 block hook 的測試對空殼會變紅。"; else echo "[mutation-gate] 有 hook 的測試擋不住空殼。" >&2; fi
exit $fail
