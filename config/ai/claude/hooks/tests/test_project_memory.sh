#!/usr/bin/env bash
# script/common/project-memory 的回歸測試：假 HOME 與假 repo，含 worktree、非 repo、缺目錄與特殊字元路徑。
set -u
H=${HELPER:-"$(cd "$(dirname "$0")/../../../../.." && pwd)/script/common/project-memory"}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
T=$(cd "$T" && pwd -P)
fail=0; bad() { echo "FAIL $*"; fail=1; }
enc() { printf '%s' "$1" | sed 's/[^A-Za-z0-9]/-/g'; }
run() { (unset CLAUDE_CONFIG_DIR; HOME="$T/home" python3 "$H" "$@" 2>&1); }
mkmem() { mkdir -p "$T/home/.claude/projects/$(enc "$1")/memory"; printf '%s\n' "$2" > "$T/home/.claude/projects/$(enc "$1")/memory/MEMORY.md"; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

mkdir -p "$T/my.repo/sub"; git -C "$T/my.repo" init -q; git -C "$T/my.repo" commit -q --allow-empty -m i
git -C "$T/my.repo" worktree add -q "$T/wt" -b w 2>/dev/null
mkmem "$T/my.repo" "- [idx](a.md) 索引內容"
exp="$T/home/.claude/projects/$(enc "$T/my.repo")/memory"

[ "$(run "$T/my.repo")" = "$exp" ] || bad "repo 根目錄路徑不符：$(run "$T/my.repo")"
[ "$(run "$T/my.repo/sub")" = "$exp" ] || bad "子目錄應解析到 repo 根"
[ "$(run "$T/wt")" = "$exp" ] || bad "worktree 應解析回主 repo：$(run "$T/wt")"
[ "$(run --index "$T/my.repo")" = "- [idx](a.md) 索引內容" ] || bad "--index 內容不符"
[ "$(run --index "$T/wt")" = "- [idx](a.md) 索引內容" ] || bad "worktree --index 應與主 repo 相同"
[ "$(cd "$T/wt" && run --index)" = "- [idx](a.md) 索引內容" ] || bad "預設 cwd 為 worktree 時 --index 不符"

mkdir -p "$T/plain"; mkmem "$T/plain" "plain 記憶"
[ "$(run "$T/plain")" = "$T/home/.claude/projects/$(enc "$T/plain")/memory" ] || bad "非 repo 應用路徑本身"
[ "$(run --index "$T/plain")" = "plain 記憶" ] || bad "非 repo --index 不符"

mkdir -p "$T/none"; out=$(run "$T/none"); rc=$?
{ [ $rc = 0 ] && [ -z "$out" ]; } || bad "缺目錄應靜默空輸出：$out"
out=$(run --index "$T/none"); [ -z "$out" ] || bad "缺目錄 --index 應空輸出：$out"

mkdir -p "$T/home/.claude/projects/$(enc "$T/plain2")/memory"; mkdir -p "$T/plain2"
out=$(run --index "$T/plain2"); [ -z "$out" ] || bad "無 MEMORY.md 應空輸出：$out"
[ $fail = 0 ] && echo "all passed (10 cases)"; exit $fail
