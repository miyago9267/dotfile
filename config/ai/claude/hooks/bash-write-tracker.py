#!/usr/bin/env python3
"""PreToolUse / PostToolUse / PostToolUseFailure(Bash) 記錄器：不解析指令，只比對 Bash 前後 git 工作區的實際變化。

用法：bash-write-tracker.py pre|post|fail|edit（stdin 為 hook JSON）。
pre：記下 `git status` 列出的每個路徑與內容 sha1 到 <state>/<session_id>/<tool_use_id>.json。
post：重算後找出內容有變的路徑，附加一行 {tool_use_id, repo, paths, agent, t0, t1} 到
<state>/<session_id>/writes.jsonl，completion-evidence-guard 讀它來認定「Bash 改過檔」。
fail（PostToolUseFailure，指令失敗）：改檔比對與 post 相同，但一律不寫驗證收據。使用者取消執行中的指令時
兩個事件都不觸發，不會有紀錄。
背景執行（run_in_background，或前景逾時後轉入背景）走 PostToolUse，tool_response 帶 backgroundTaskId，觸發時指令
還沒結束、成敗未知，所以 post 不寫收據；要取得收據須在前景重跑驗證。改檔只比對到觸發當下，之後才改的檔不會被記錄。
edit（PostToolUse Edit 類）：把 {agent, path, t} 記進 edits.jsonl。並行時 post 會扣掉同一時間窗內
其他 agent（agent_id 不同，沒有 agent_id 視為 main）用 Edit 類工具改的路徑，避免算到這次 Bash 頭上；
其他 agent 的 Bash 時間窗重疊則由 guard 讀取時扣除。
驗證收據：pre 時若指令在指令位置執行驗證（completion-evidence-guard 的 verify_offset，用 importlib 載入；
heredoc 與引號內只是提到不算），
用暫存 index（複製真 index、`git add -A`、`git write-tree`）算出工作區 tree 存進 pre 檔（verify_tree、
receipt、command）；post（指令成功或轉入背景時觸發，後者不寫）讀到後附加 {tree, t, cmd} 到收據檔，路徑由
push-receipt-guard.py 的 receipt_file 決定（RECEIPT_STATE 可覆寫），push-receipt-guard 讀它放行推送。
算 tree 失敗不影響原本的 snapshot 記錄；反過來 git status 逾時也不影響收據（pre 檔照寫、post 先寫收據再做 snapshot）。
state 預設 ~/.claude/state/bash-write，可用 BASH_WRITE_STATE 覆寫。
非 git、解析失敗、git 逾時一律靜默 exit 0，不擋 Bash，也不輸出 permissionDecision。
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time

GIT_TIMEOUT = 2
VERIFY_GIT_TIMEOUT = 8
GRACE = 1.0  # post 記錄時間比 Bash 結束晚一點，窗尾放寬
CLEAN = "clean"
DELETED = "deleted"


def git(cwd: str, *args: str, timeout: float = GIT_TIMEOUT, env: dict | None = None) -> bytes:
    return subprocess.run(
        ["git", "-C", cwd, *args], capture_output=True, timeout=timeout, check=True, env=env
    ).stdout


def load_sibling(filename: str):
    here = os.path.dirname(os.path.abspath(__file__))
    spec = importlib.util.spec_from_file_location(filename.replace("-", "_").removesuffix(".py"), os.path.join(here, filename))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def verify_receipt_info(cwd: str, command: str) -> dict:
    """驗證類指令：回傳 {verify_tree, receipt, command}；收據的 repo 由指令的 cd / git -C 決定。
    不是驗證指令、目標不是 git repo 或任何失敗都回傳空 dict。"""
    try:
        off = load_sibling("completion-evidence-guard.py").verify_offset(command)
        if off is None:
            return {}
        push = load_sibling("push-receipt-guard.py")
        target = push.target_dir(cwd, command[:off], command[:off])
        if not os.path.isdir(target):
            return {}
        root = git(target, "rev-parse", "--show-toplevel").decode().strip()
        receipt = push.receipt_file(root)
        src = os.path.join(root, git(root, "rev-parse", "--git-path", "index").decode().strip())
        fd, tmp = tempfile.mkstemp(prefix="receipt-index-")
        os.close(fd)
        try:
            if os.path.exists(src):
                with open(src, "rb") as a, open(tmp, "wb") as b:
                    b.write(a.read())
            else:
                os.remove(tmp)
            env = {**os.environ, "GIT_INDEX_FILE": tmp}
            git(root, "add", "-A", timeout=VERIFY_GIT_TIMEOUT, env=env)
            tree = git(root, "write-tree", timeout=VERIFY_GIT_TIMEOUT, env=env).decode().strip()
        finally:
            if os.path.exists(tmp):
                os.remove(tmp)
        return {"verify_tree": tree, "receipt": receipt, "command": command}
    except Exception:
        return {}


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
    if mode not in ("pre", "post", "fail", "edit") or not session or "/" in session:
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
    if mode == "pre":
        info = verify_receipt_info(cwd, str((payload.get("tool_input") or {}).get("command") or ""))
        try:
            root, now = snapshot(cwd)
        except Exception:
            if not info:
                return
            root, now = None, {}
        os.makedirs(base, exist_ok=True)
        with open(pre_file, "w", encoding="utf-8") as fh:
            json.dump({"repo": root, "state": now, "t0": time.time(), **info}, fh)
        return
    with open(pre_file, encoding="utf-8") as fh:
        before = json.load(fh)
    os.remove(pre_file)
    response = payload.get("tool_response")
    background = isinstance(response, dict) and bool(response.get("backgroundTaskId"))
    if mode == "post" and not background and before.get("verify_tree") and before.get("receipt"):
        try:
            os.makedirs(os.path.dirname(before["receipt"]), exist_ok=True)
            with open(before["receipt"], "a", encoding="utf-8") as fh:
                fh.write(json.dumps({"tree": before["verify_tree"], "t": time.time(), "cmd": before.get("command", "")}, ensure_ascii=False) + "\n")
        except OSError:
            pass
    root, now = snapshot(cwd)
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
