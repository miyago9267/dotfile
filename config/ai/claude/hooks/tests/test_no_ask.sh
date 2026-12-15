#!/usr/bin/env bash
# R35：hooks 目錄沒有任何輸出 permissionDecision ask 的程式碼（bypass 模式下 ask 仍會跳 Yes/No 等人）。
# 以輸出 JSON 的寫法為準：註解行（# 開頭）不算；程式碼裡的 ask 決定寫法有
#   permissionDecision 後面接 ask、emit ask、consider N ask、dec=ask / sql=ask 這類賦值、"decision": "ask"。
# HOOKS_DIR 可用環境變數覆寫（teeth check 用）。
set -u
HOOKS_DIR=${HOOKS_DIR:-"$(cd "$(dirname "$0")/.." && pwd)"}
fail=0; n=0
pat='permissionDecision["'"'"']?[[:space:]]*[:=][[:space:]]*\\?["'"'"']?ask|(^|[^[:alnum:]_])emit[[:space:]]+ask|consider[[:space:]]+[0-9]+[[:space:]]+ask|(dec|decision|sql)=["'"'"']?ask|["'"'"']decision["'"'"']?[[:space:]]*[:=][[:space:]]*["'"'"']ask'
for f in "$HOOKS_DIR"/*.sh "$HOOKS_DIR"/*.py; do
  [ -e "$f" ] || continue
  n=$((n + 1))
  hits=$(grep -nE "$pat" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' || true)
  [ -z "$hits" ] || { echo "FAIL $(basename "$f") 含輸出 ask 的寫法："; printf '%s\n' "$hits"; fail=1; }
done
[ "$n" -gt 10 ] || { echo "FAIL 掃到的檔案太少（$n），HOOKS_DIR=$HOOKS_DIR"; fail=1; }

# 自證會咬：合成一個含 ask 輸出的假 hook 目錄，掃描必須失敗
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for i in 1 2 3 4 5 6 7 8 9 10 11; do : > "$T/x$i.sh"; done
printf '%s\n' "jq -n '{hookSpecificOutput:{permissionDecision:\"ask\"}}'" > "$T/bad1.sh"
printf '%s\n' 'emit ask "x"' > "$T/bad2.sh"
printf '%s\n' 'print(json.dumps({"permissionDecision": "ask"}))' > "$T/bad3.py"
printf '%s\n' '# emit ask 只出現在註解' > "$T/ok.sh"
if [ -z "${NO_ASK_INNER:-}" ]; then
  nn=$(NO_ASK_INNER=1 HOOKS_DIR="$T" bash "$0" 2>&1 | grep -c '^FAIL .*含輸出 ask')
  [ "$nn" = 3 ] || { echo "FAIL 自證：預期抓到 3 個檔，實際 $nn"; fail=1; }
fi
[ $fail = 0 ] && echo "all passed ($n files scanned)"; exit $fail
