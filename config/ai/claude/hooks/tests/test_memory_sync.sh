#!/usr/bin/env bash
# script/utils/claude-memory-sync 的回歸測試：全程使用 mktemp 的假 HOME 與假 ssh，不連任何真實主機。
# 假 ssh 把「主機名」對應到 $ROOT/hosts/<名稱> 當作遠端 HOME，用 CMS_SSH / CMS_TARGETS 注入。
set -u
SYNC=${SYNC:-"$(cd "$(dirname "$0")/../../../../.." && pwd)/script/utils/claude-memory-sync"}
[ "$(uname)" = Darwin ] || { echo "SKIP 同步程式只在 macOS 執行"; exit 0; }
ROOT=$(mktemp -d) || exit 1
trap 'rm -rf "$ROOT"' EXIT
FAKE="$ROOT/fake-ssh"
cat >"$FAKE" <<'EOF'
#!/usr/bin/env bash
# 假 ssh：略過 -o/-p 選項，第一個非選項參數是主機名，其後是指令；$FAKE_ROOT/down/<主機> 存在代表連不上。
while [ $# -gt 0 ]; do
  case "$1" in -o|-p) shift 2 ;; -*) shift ;; *) break ;; esac
done
host=$1; shift
case "$host" in fake*) ;; *) echo "假 ssh 拒絕非 fake 主機: $host" >&2; exit 99 ;; esac
[ -e "$FAKE_ROOT/down/$host" ] && exit 255
mkdir -p "$FAKE_ROOT/hosts/$host/.claude/projects"
HOME="$FAKE_ROOT/hosts/$host" exec bash -c "$1"
EOF
chmod +x "$FAKE"
export FAKE_ROOT="$ROOT" CMS_SSH="$FAKE"
MAC="$ROOT/mac"; mkdir -p "$MAC/.claude/projects" "$ROOT/down"
TWO='{"itrd":[["fakeA"]],"aluo":[["fakeB"]]}'
fail=0; n=0

mac() { echo "$MAC/.claude/projects/-Users-miyago-$1/memory/$2"; }      # 專案 檔名
rem() { echo "$ROOT/hosts/$1/.claude/projects/-home-miyago-$2/memory/$3"; } # 主機 專案 檔名
put() { mkdir -p "$(dirname "$1")"; printf '%s' "$2" >"$1"; }
sync() { HOME="$MAC" CMS_TARGETS="${TARGETS:-$TWO}" python3 -I "$SYNC" "$@" 2>&1; }
check() { # 名稱 條件結果(0=通過)
  n=$((n + 1)); [ "$2" = 0 ] || { echo "FAIL $1"; fail=1; }
}
same() { [ "$(cat "$1" 2>/dev/null)" = "$2" ]; }
reset() { rm -rf "$MAC/.claude" "$ROOT/hosts" "$ROOT/down"/*; mkdir -p "$MAC/.claude/projects"; }

# 1 單邊新增：遠端新增到本機、本機新增到遠端，且經由 Mac 傳給另一台
reset
put "$(rem fakeA p a.md)" "from A"; put "$(mac p b.md)" "from mac"
out=$(sync)
same "$(mac p a.md)" "from A"; check add_remote_to_mac $?
same "$(rem fakeB p a.md)" "from A"; check add_A_reaches_B $?
same "$(rem fakeA p b.md)" "from mac"; check add_mac_to_A $?
same "$(rem fakeB p b.md)" "from mac"; check add_mac_to_B $?
[ -f "$MAC/.claude/memory-sync/state.json" ] && [ -f "$MAC/.claude/memory-sync/state-aluo.json" ]; check per_target_state_files $?

# 2 單邊刪除：Mac 刪除傳到兩台；遠端 A 刪除傳到 Mac 與 B
sync >/dev/null
rm "$(mac p b.md)"; out=$(sync)
[ ! -e "$(rem fakeA p b.md)" ] && [ ! -e "$(rem fakeB p b.md)" ]; check delete_on_mac_propagates $?
rm "$(rem fakeA p a.md)"; sync >/dev/null
[ ! -e "$(mac p a.md)" ] && [ ! -e "$(rem fakeB p a.md)" ]; check delete_on_A_propagates $?

# 3 兩邊都改：衝突，較新的留下，較舊的進 conflicts
reset
put "$(rem fakeA p c.md)" "v1"; sync >/dev/null
put "$(mac p c.md)" "mac edit"; touch -t 202001010000 "$(mac p c.md)"
put "$(rem fakeA p c.md)" "A edit"
out=$(sync)
same "$(mac p c.md)" "A edit" && same "$(rem fakeA p c.md)" "A edit"; check conflict_newer_wins $?
grep -rqx "mac edit" "$MAC/.claude/memory-sync/conflicts" 2>/dev/null; check conflict_older_saved $?
printf '%s' "$out" | grep -q 'itrd.*conflicts 1'; check conflict_counted $?

# 4 MEMORY.md 聯集
reset
put "$(rem fakeA p MEMORY.md)" $'- [one](one.md) - 1\n'; put "$(rem fakeA p one.md)" "1"
sync >/dev/null
printf '%s\n' '- [two](two.md) - 2' >>"$(mac p MEMORY.md)"; put "$(mac p two.md)" "2"
printf '%s\n' '- [three](three.md) - 3' >>"$(rem fakeA p MEMORY.md)"; put "$(rem fakeA p three.md)" "3"
sync >/dev/null; sync >/dev/null
ok=0; for f in "$(mac p MEMORY.md)" "$(rem fakeA p MEMORY.md)" "$(rem fakeB p MEMORY.md)"; do
  for w in one two three; do grep -q "($w.md)" "$f" || ok=1; done
done
check memory_index_union $ok
[ "$(wc -l <"$(mac p MEMORY.md)")" = "$(wc -l <"$(rem fakeB p MEMORY.md)")" ]; check memory_index_same_lines $?

# 5 沒有 state 的第一次同步：不刪檔；一邊有就複製；兩邊不同進 conflicts
reset
put "$(mac p only-mac.md)" "m"; put "$(rem fakeA p only-A.md)" "a"
put "$(mac p both.md)" "mac side"; touch -t 202001010000 "$(mac p both.md)"
put "$(rem fakeA p both.md)" "A side"
before=$(find "$MAC/.claude/projects" "$ROOT/hosts" -type f | wc -l)
dry=$(sync --dry-run)
printf '%s' "$dry" | grep -q 'del local 0, del remote 0'; check first_sync_dry_run_no_delete $?
[ ! -e "$MAC/.claude/memory-sync/state.json" ]; check dry_run_writes_no_state $?
out=$(sync)
printf '%s' "$out" | grep -q 'itrd.*del local 0, del remote 0'; check first_sync_no_delete_log $?
same "$(mac p only-A.md)" "a" && same "$(rem fakeA p only-mac.md)" "m"; check first_sync_copies_one_sided $?
same "$(mac p both.md)" "A side" && grep -rqx "mac side" "$MAC/.claude/memory-sync/conflicts"; check first_sync_conflict $?
[ -f "$(mac p only-mac.md)" ] && [ -f "$(rem fakeA p only-A.md)" ]; check first_sync_keeps_files $?

# 6 B 的變更經由 Mac 傳到 A（A 在 B 之前同步，所以要下一次觸發才到）
reset
put "$(rem fakeB p fromB.md)" "b"
sync >/dev/null
[ -e "$(mac p fromB.md)" ] && [ ! -e "$(rem fakeA p fromB.md)" ]; check B_to_mac_first_run $?
sync >/dev/null
same "$(rem fakeA p fromB.md)" "b"; check B_to_A_second_run $?

# 7 target 連不上：跳過並記一行，不影響其他 target
reset
put "$(mac p keep.md)" "k"; touch "$ROOT/down/fakeA"
out=$(sync)
printf '%s' "$out" | grep -q 'claude-memory-sync\[itrd\]: unreachable, skipped'; check unreachable_logged $?
same "$(rem fakeB p keep.md)" "k"; check other_target_still_synced $?
[ ! -e "$MAC/.claude/memory-sync/state.json" ]; check unreachable_state_untouched $?
[ -e "$(mac p keep.md)" ]; check unreachable_no_delete $?

[ $fail = 0 ] && echo "PASS test_memory_sync ($n checks)"
exit $fail
