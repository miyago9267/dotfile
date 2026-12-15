#!/usr/bin/env bash
# script/common/check-patch（codex-agy-routing R4）的回歸測試：diff 一律寫進 mktemp，secret 樣式用字串拼接，
# 不讓本檔本身像 secret。
set -u
CHK=${CHK:-"$(cd "$(dirname "$0")/../../../../.." && pwd)/script/common/check-patch"}
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fail=0; n=0
mkdiff() { # name path added-line
  printf 'diff --git a/%s b/%s\nnew file mode 100644\n--- /dev/null\n+++ b/%s\n@@ -0,0 +1,2 @@\n+ok line\n+%s\n' "$2" "$2" "$2" "$3" > "$T/$1.diff"
}
check() { # name expect(hit|clean) [pattern in output]
  n=$((n + 1))
  out=$("$CHK" "$T/$1.diff" 2>&1); rc=$?
  if [ "$2" = hit ]; then
    { [ $rc = 1 ] && printf '%s' "$out" | grep -q -- "$3"; } || { echo "FAIL $1 expect hit rc=$rc out=$out"; fail=1; }
  else
    [ $rc = 0 ] || { echo "FAIL $1 expect clean rc=$rc out=$out"; fail=1; }
  fi
}
mkdiff clean src/a.py 'def add(a, b): return a + b'
check clean clean
mkdiff ai_path .ai/notes.md 'hello'
check ai_path hit '\.ai/ 路徑'
mkdiff nested_ai pkg/.ai/x.txt 'hello'
check nested_ai hit '\.ai/ 路徑'
mkdiff env_file .env.local 'A=1'
check env_file hit '\.env 檔'
mkdiff pem certs/server.pem 'x'
check pem hit '金鑰或憑證檔'
mkdiff aws src/c.py "k = '$(printf 'AKIA%s' ABCDEFGHIJKLMNOP)'"
check aws hit 'AWS access key.*src/c.py:2'
mkdiff gh src/c.py "t = '$(printf 'ghp_%s' abcdefghijklmnopqrstuvwxyz0123456789)'"
check gh hit 'GitHub token'
mkdiff pk src/k.txt "$(printf -- '-----BEGIN %s PRIVATE KEY-----' RSA)"
check pk hit '私鑰區塊'
mkdiff assign src/c.py "password = \"$(printf 'hunter%s' 2222222222)\""
check assign hit '疑似寫死的憑證值'
mkdiff envref src/c.py 'password = os.environ["PW"]'
check envref clean
# 只有刪除行含 secret 樣式不算
printf 'diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,2 +1,1 @@\n-%s\n context\n' "$(printf 'AKIA%s' ABCDEFGHIJKLMNOP)" > "$T/del.diff"
check del clean
# stdin 與讀不到檔
n=$((n + 1)); out=$("$CHK" - < "$T/ai_path.diff" 2>&1); [ $? = 1 ] || { echo "FAIL stdin"; fail=1; }
n=$((n + 1)); "$CHK" "$T/none.diff" >/dev/null 2>&1; [ $? = 2 ] || { echo "FAIL missing_file rc"; fail=1; }
# 輸出不含 secret 內容
n=$((n + 1)); out=$("$CHK" "$T/aws.diff" 2>&1); printf '%s' "$out" | grep -q 'ABCDEFGHIJKLMNOP' && { echo "FAIL 輸出含 secret 內容"; fail=1; }
[ $fail = 0 ] && echo "all passed ($n cases)"; exit $fail
