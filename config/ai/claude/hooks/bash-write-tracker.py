#!/usr/bin/env python3
"""PreToolUse / PostToolUse(Bash) 記錄器：不解析指令，只比對 Bash 前後 git 工作區的實際變化。

用法：bash-write-tracker.py pre|post|edit（stdin 為 hook JSON）。
pre：記下 `git status` 列出的每個路徑與內容 sha1 到 <state>/<session_id>/<tool_use_id>.json。
post：重算後找出內容有變的路徑，附加一行 {tool_use_id, repo, paths, agent, t0, t1} 到
<state>/<session_id>/writes.jsonl，completion-evidence-guard 讀它來認定「Bash 改過檔」。
edit（PostToolUse Edit 類）：把 {agent, path, t} 記進 edits.jsonl。並行時 post 會扣掉同一時間窗內
其他 agent（agent_id 不同，沒有 agent_id 視為 main）用 Edit 類工具改的路徑，避免算到這次 Bash 頭上；
其他 agent 的 Bash 時間窗重疊則由 guard 讀取時扣除。
state 預設 ~/.claude/state/bash-write，可用 BASH_WRITE_STATE 覆寫。
非 git、解析失敗、git 逾時一律靜默 exit 0，不擋 Bash，也不輸出 permissionDecision。
"""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import time

GIT_TIMEOUT = 2
GRACE = 1.0  # post 記錄時間比 Bash 結束晚一點，窗尾放寬
CLEAN = "clean"
DELETED = "deleted"


def git(cwd: str, *args: str) -> bytes:
    return subprocess.run(
        ["git", "-C", cwd, *args], capture_output=True, timeout=GIT_TIMEOUT, check=True
    ).stdout


def snapshot(cwd: str) -> tuple[str, dict[str, str]]:
    root = git(cwd, "rev-parse", "--show-toplevel").decode().strip()
    fields = git(root, "status", "--porcelain=v1", "-z", "--untracked-files=all").decode(errors="replace").split("\0")
    state: dict[str, str] = {}
    i = 0
    while i < len(fields):
        entry = fields[i]
        i += 1
        if len(entry) < 4:
            continue
        paths = [entry[3:]]
        if entry[0] in "RC":  # rename / copy 後面多一個來源路徑
            if i < len(fields):
                paths.append(fields[i])
            i += 1
        for p in paths:
            try:
                with open(os.path.join(root, p), "rb") as fh:
                    state[p] = hashlib.sha1(fh.read()).hexdigest()
            except IsADirectoryError:
                continue
            except OSError:
                state[p] = DELETED
    return root, state


def other_agent_edits(base: str, agent: str, lo: float, hi: float) -> set[str]:
    out: set[str] = set()
    try:
        with open(os.path.join(base, "edits.jsonl"), encoding="utf-8") as fh:
            for line in fh:
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                if e.get("agent") != agent and lo <= e.get("t", 0) <= hi:
                    out.add(os.path.realpath(e["path"]))
    except OSError:
        pass
    return out


def main() -> None:
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    payload = json.load(sys.stdin)
    session = str(payload.get("session_id") or "")
    cwd = payload.get("cwd") or os.getcwd()
    if mode not in ("pre", "post", "edit") or not session or "/" in session:
        return
    agent = str(payload.get("agent_id") or "main")
    tool_use = str(payload.get("tool_use_id") or "single")
    if "/" in tool_use:
        return
    base = os.path.join(os.environ.get("BASH_WRITE_STATE") or os.path.expanduser("~/.claude/state/bash-write"), session)
    pre_file = os.path.join(base, f"{tool_use}.json")
    if mode == "edit":
        path = (payload.get("tool_input") or {}).get("file_path") or (payload.get("tool_input") or {}).get("notebook_path")
        if path:
            os.makedirs(base, exist_ok=True)
            with open(os.path.join(base, "edits.jsonl"), "a", encoding="utf-8") as fh:
                fh.write(json.dumps({"agent": agent, "path": path, "t": time.time()}, ensure_ascii=False) + "\n")
        return
    root, now = snapshot(cwd)
    if mode == "pre":
        os.makedirs(base, exist_ok=True)
        with open(pre_file, "w", encoding="utf-8") as fh:
            json.dump({"repo": root, "state": now, "t0": time.time()}, fh)
        return
    with open(pre_file, encoding="utf-8") as fh:
        before = json.load(fh)
    os.remove(pre_file)
    if before.get("repo") != root:
        return
    old = before["state"]
    t0, t1 = float(before.get("t0") or 0), time.time()
    others = other_agent_edits(base, agent, t0, t1 + GRACE)
    changed = sorted(
        p for p in old.keys() | now.keys()
        if old.get(p, CLEAN) != now.get(p, CLEAN) and os.path.realpath(os.path.join(root, p)) not in others
    )
    if changed:
        row = {"tool_use_id": tool_use, "repo": root, "paths": changed, "agent": agent, "t0": t0, "t1": t1}
        with open(os.path.join(base, "writes.jsonl"), "a", encoding="utf-8") as fh:
            fh.write(json.dumps(row, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
