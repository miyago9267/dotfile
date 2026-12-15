#!/usr/bin/env python3
"""PreToolUse(Bash) hook：推送（git push）或開 PR（gh pr create）前，要求「要推出去的內容」有成功驗證過的收據。

收據由 bash-write-tracker.py 產生：驗證類 Bash（在指令位置執行 completion-evidence-guard 認定的驗證指令，見 verify_offset）成功結束時，
記下當時工作區的 tree，存在 ${RECEIPT_STATE:-~/.claude/state/receipts}/<sha1(realpath(git common dir))[:16]>.jsonl。
檢查流程：
1. 指令含 `git [-C dir] push` 或 `gh pr create` 才檢查，其他一律不輸出。
2. 推送位置之前的片段若含 commit / merge / rebase / cherry-pick / am / revert / pull / reset，直接擋下，
   要求拆成兩個 Bash 呼叫（否則看不到最後要推的內容）。
3. 目標 repo = payload cwd 套用推送前的 `cd X`（&&、; 之後）與 `-C X`。
4. 要推的路徑 = `git log HEAD --not --remotes` 動到的檔案，去掉 .md / .txt；空的就放行。
5. 讀收據檔最後 50 行（新到舊），只要有一張 tree 在這些路徑上與 HEAD 沒有差異就放行；否則擋下。
限制：只比對路徑內容，不判斷驗證指令是否真的測到這些檔；不解析 shell 引號與變數，指令字串裡的
`git push` 即使在引號內也會被當成推送；收據只有成功（exit 0）的驗證才會留下。
不是 git repo、沒有 HEAD、任何例外或 git 逾時一律靜默放行（fail open）。
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import sys

GIT_TIMEOUT = 5
DOC_SUFFIXES = (".md", ".txt")
MAX_RECEIPTS = 50
PUSH = re.compile(r"(?:^|[\s;&|(])git((?:\s+(?:-C\s+\S+|-c\s+\S+|--[\w-]+(?:=\S+)?))*)\s+push(?=\s|$|;|&|\|)")
PR_CREATE = re.compile(r"(?:^|[\s;&|(])gh\s+pr\s+create(?=\s|$|;|&|\|)")
MUTATING = re.compile(
    r"(?:^|[\s;&|(])git(?:\s+(?:-C\s+\S+|-c\s+\S+|--[\w-]+(?:=\S+)?))*\s+(?:commit|merge|rebase|cherry-pick|am|revert|pull|reset)(?=\s|$|;|&|\|)"
)
CD = re.compile(r"(?:^|(?<=[;&|(]))\s*cd\s+(\S+)\s*(?:&&|;)")
DASH_C = re.compile(r"-C\s+(\S+)")


def git(cwd: str, *args: str) -> str:
    return subprocess.run(
        ["git", "--no-optional-locks", *args], cwd=cwd, capture_output=True, timeout=GIT_TIMEOUT, check=True
    ).stdout.decode(errors="replace")


def receipt_file(cwd: str) -> str:
    """回傳 cwd 所屬 repo 的收據檔路徑；不是 git repo 會丟例外。"""
    common = os.path.realpath(os.path.join(cwd, git(cwd, "rev-parse", "--git-common-dir").strip()))
    key = hashlib.sha1(common.encode()).hexdigest()[:16]
    base = os.environ.get("RECEIPT_STATE") or os.path.expanduser("~/.claude/state/receipts")
    return os.path.join(base, key + ".jsonl")


def unquote(p: str) -> str:
    return os.path.expanduser(p.strip("'\""))


def target_dir(cwd: str, prefix: str, flags: str) -> str:
    for m in CD.finditer(prefix):
        cwd = os.path.join(cwd, unquote(m.group(1)))
    for m in DASH_C.finditer(flags):
        cwd = os.path.join(cwd, unquote(m.group(1)))
    return cwd


def deny(reason: str) -> None:
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse", "permissionDecision": "deny",
        "permissionDecisionReason": "push-receipt-guard: " + reason}}, ensure_ascii=False))


def main() -> None:
    payload = json.load(sys.stdin)
    cmd = str((payload.get("tool_input") or {}).get("command") or "")
    m = PUSH.search(cmd)
    flags = m.group(1) if m else ""
    m = m or PR_CREATE.search(cmd)
    if not m:
        return
    prefix = cmd[:m.start()]
    if MUTATING.search(prefix):
        deny("同一個 Bash 指令裡有 commit / merge / rebase / pull / reset 等會改變 HEAD 的動作，"
             "看不到最後要推的內容。請拆成兩個 Bash 呼叫：先提交，驗證，再單獨推送。")
        return
    cwd = target_dir(payload.get("cwd") or os.getcwd(), prefix, flags)
    git(cwd, "rev-parse", "--verify", "-q", "HEAD")
    paths = [p for p in git(cwd, "log", "--no-renames", "--format=", "--name-only", "HEAD", "--not", "--remotes").split("\n")
             if p and not p.endswith(DOC_SUFFIXES)]
    paths = sorted(set(paths))
    if not paths:
        return
    try:
        with open(receipt_file(cwd), encoding="utf-8") as fh:
            lines = fh.readlines()[-MAX_RECEIPTS:]
    except OSError:
        lines = []
    for line in reversed(lines):
        try:
            tree = json.loads(line)["tree"]
        except (ValueError, KeyError, TypeError):
            continue
        r = subprocess.run(["git", "--literal-pathspecs", "diff", "--quiet", tree, "HEAD", "--", *paths],
                           cwd=cwd, capture_output=True, timeout=GIT_TIMEOUT)
        if r.returncode == 0:
            return
    shown = "、".join(paths[:5]) + (f" 等 {len(paths)} 個" if len(paths) > 5 else "")
    deny(f"要推送的提交動到 {shown}，但找不到在這份內容上成功跑過的驗證。"
         "請先在這個內容上跑一次成功的測試或檢查（獨立的 Bash 呼叫），再推送；"
         "工作區混有別人的改動時，用 git worktree add 在 HEAD 上跑。")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
