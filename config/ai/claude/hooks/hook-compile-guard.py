#!/usr/bin/env python3
"""PreToolUse(Edit|Write|MultiEdit)：寫入 hooks 目錄（含 tests/）下的 .py / .sh 前，先模擬寫入後的內容並檢查語法（SPEC R21）。

Write 用 content；Edit / MultiEdit 把 old → new 套到現有檔（找不到 old、檔案不存在時無從模擬，放行，
交給工具自己報錯）。.py 以 python3 -m py_compile、.sh 以 bash -n 檢查（寫到 mktemp 檔），失敗 deny 並附錯誤行。
只管路徑含 /config/ai/claude/hooks/ 的檔，所以 worktree 與 live 都適用；其他檔、無法解析的輸入放行。
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile

MARK = "/config/ai/claude/hooks/"


def simulate(tool: str, ti: dict, path: str) -> str | None:
    if tool == "Write":
        c = ti.get("content")
        return c if isinstance(c, str) else None
    edits = ti.get("edits") if tool == "MultiEdit" else [ti]
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except OSError:
        return None
    for e in edits or []:
        old, new = e.get("old_string"), e.get("new_string")
        if not isinstance(old, str) or not isinstance(new, str) or old not in text:
            return None
        text = text.replace(old, new) if e.get("replace_all") else text.replace(old, new, 1)
    return text


def check(path: str, content: str) -> str | None:
    suffix = os.path.splitext(path)[1]
    cmd = {".py": [sys.executable, "-m", "py_compile"], ".sh": ["bash", "-n"]}.get(suffix)
    if not cmd:
        return None
    with tempfile.TemporaryDirectory() as d:
        tmp = os.path.join(d, "check" + suffix)
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(content)
        env = {**os.environ, "PYTHONDONTWRITEBYTECODE": "1"}
        try:
            p = subprocess.run(cmd + [tmp], capture_output=True, text=True, timeout=3, env=env)
        except Exception:
            return None
        if p.returncode == 0:
            return None
        return (p.stderr or p.stdout).strip().replace(tmp, os.path.basename(path))[-600:]


def main() -> None:
    try:
        payload = json.load(sys.stdin)
        tool, ti = payload.get("tool_name"), payload.get("tool_input")
        path = str(ti.get("file_path") or "")
        if tool not in ("Edit", "Write", "MultiEdit") or MARK not in path:
            return
        content = simulate(tool, ti, path)
        err = check(path, content) if content is not None else None
    except Exception:
        return
    if err:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse", "permissionDecision": "deny",
            "permissionDecisionReason": (
                f"hook-compile-guard: 寫入後 {os.path.basename(path)} 無法通過語法檢查，live hook 不能有壞掉的中間態。{err}\n"
                "改成一次寫入完整且可編譯的內容；要分段修改就先在 git worktree 或暫存複本改完測過，再整檔複製回來。"
            )}}, ensure_ascii=False))


if __name__ == "__main__":
    main()
