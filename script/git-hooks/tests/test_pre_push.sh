#!/usr/bin/env bash
# script/git-hooks/pre-push 的回歸測試：假 repo + 假 bare remote，真的用 git push 觸發 hook。
# fixture 由 test_rules_audit.build() 產生（綠案例 registry），HOOK 可用環境變數覆寫
# （teeth check：換成永遠 exit 0 的空殼時本測試必須失敗）。
set -u
HOOK=${HOOK:-"$(cd "$(dirname "$0")/.." && pwd)/pre-push"}
COMMON="$(cd "$(dirname "$0")/../../common" && pwd)"; export COMMON
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
R="$T/repo"; REMOTE="$T/remote.git"
fail=0; n=0

check() {
  local name=$1 c; shift; n=$((n + 1))
  for c in "$@"; do
    eval "$c" || { echo "FAIL $name: $c"; fail=1; return; }
  done
}

git init -q --bare "$REMOTE"
git init -q -b main "$R"
git -C "$R" config user.email t@example.invalid
git -C "$R" config user.name t
# hook 用自己的位置找 ../common/rules_audit.py，所以放進與真 repo 相同的相對佈局
mkdir -p "$T/lay/git-hooks"; ln -s "$COMMON" "$T/lay/common"
cp "$HOOK" "$T/lay/git-hooks/pre-push"; chmod +x "$T/lay/git-hooks/pre-push"
git -C "$R" config core.hooksPath "$T/lay/git-hooks"
git -C "$R" remote add origin "$REMOTE"

python3 -I - "$COMMON" "$R" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import test_rules_audit as t
t.build(sys.argv[2])
PY
git -C "$R" add -A; git -C "$R" commit -qm base --no-verify

push() { git -C "$R" push "$@" > "$T/out" 2> "$T/err"; rc=$?; }
remote_has() { git -C "$REMOTE" rev-parse -q --verify "$1" > /dev/null; }

# 1. 乾淨 commit 推送成功
push origin main
check clean_push '[ $rc = 0 ]' "remote_has refs/heads/main"

# 2. 稽核失敗的 commit 被擋，remote 不變，訊息寫明修法
good=$(git -C "$R" rev-parse HEAD)
printf -- '- 沒登記的新規則\n' >> "$R/config/ai/AGENTS.md"
git -C "$R" commit -qam bad --no-verify
bad=$(git -C "$R" rev-parse HEAD)
push origin main
check bad_push_blocked '[ $rc != 0 ]' "[ \"\$(git -C '$REMOTE' rev-parse refs/heads/main)\" = $good ]" \
  "grep -q '未登記的 bullet' '$T/err'" "grep -q 'no-verify' '$T/err'"

# 3. 只稽核 tip：壞 commit 之後再補登記，tip 乾淨就放行
python3 -I - "$R" <<'PY'
import json, sys, os
sys.path.insert(0, os.environ["COMMON"])
import rules_audit as ra
root = sys.argv[1]
p = os.path.join(root, ra.REGISTRY)
reg = json.load(open(p))
reg["rules"].append({"id": "AG-099", "file": "config/ai/AGENTS.md", "text_sha": ra.sha("沒登記的新規則"),
                     "layer": "judgment", "enforcer": None, "test": None, "origin": "x"})
reg["text_budget_bytes"] += 100
json.dump(reg, open(p, "w"))
PY
git -C "$R" commit -qam fix --no-verify
push origin main
check tip_only_audited '[ $rc = 0 ]' "[ \"\$(git -C '$REMOTE' rev-parse refs/heads/main)\" = \"\$(git -C '$R' rev-parse HEAD)\" ]"

# 4. 刪除 ref 放行（即使本地 tip 壞掉也不看）
git -C "$R" branch topic
push origin topic
check topic_push '[ $rc = 0 ]' "remote_has refs/heads/topic"
push origin :topic
check delete_allowed '[ $rc = 0 ]' "! remote_has refs/heads/topic"

# 5. 推送 tag 指向壞 commit 也擋（local sha 是 tag object，要解析到 commit）
git -C "$R" checkout -q -b badtip
printf -- '- 又一條沒登記\n' >> "$R/config/ai/AGENTS.md"
git -C "$R" commit -qam bad2 --no-verify
git -C "$R" tag -a v1 -m v1
push origin v1
check tag_blocked '[ $rc != 0 ]' "! remote_has refs/tags/v1"

# 6. 缺 python3 時印提示並放行
mkdir -p "$T/nopy"
# 用 wrapper 而非 symlink：Git Bash 的 ln 會複製 exe，離開原目錄就載不到 DLL
for b in git bash cat sed tr dirname; do
  p=$(command -v "$b") && printf '#!/bin/sh\nexec "%s" "$@"\n' "$p" > "$T/nopy/$b" && chmod +x "$T/nopy/$b"
done
sha=$(git -C "$R" rev-parse HEAD)
(cd "$R" && printf 'refs/heads/badtip %s refs/heads/badtip %s\n' "$sha" 0000000000000000000000000000000000000000 \
  | PATH="$T/nopy" /bin/bash "$T/lay/git-hooks/pre-push" origin x) > "$T/out" 2> "$T/err"; rc=$?
check missing_python_allows '[ $rc = 0 ]' "grep -q '缺 python3' '$T/err'"

# 7. python3 存在但跑不起來（Windows Store 假捷徑）時，視同缺 python3 放行
mkdir -p "$T/stubpy"
printf '#!/bin/sh\necho "Python was not found" >&2\nexit 49\n' > "$T/stubpy/python3"; chmod +x "$T/stubpy/python3"
(cd "$R" && printf 'refs/heads/badtip %s refs/heads/badtip %s\n' "$sha" 0000000000000000000000000000000000000000 \
  | PATH="$T/stubpy:$PATH" /bin/bash "$T/lay/git-hooks/pre-push" origin x) > "$T/out" 2> "$T/err"; rc=$?
check stub_python_allows '[ $rc = 0 ]' "grep -q '缺 python3' '$T/err'"

[ $fail = 0 ] && echo "all $n checks passed"
exit $fail
