#!/usr/bin/env python3
"""PreToolUse(Agent|Task) hook：shoal role 一律以 shoal:<role> 派工，且 shoal role 不指定 model。

- subagent_type 是裸名（scout、applier、executor 等 shoal role 名稱）→ deny，要求改成 shoal:<name>。
- subagent_type 以 shoal: 開頭且帶 model → deny，要求拿掉 model。
輸入無法解析時視為沒有這次派工要檢查，不輸出。
"""
from __future__ import annotations

import json
import sys

BARE_ROLES = {
    "scout", "applier", "executor", "verifier", "plan-critic",
    "security-reviewer", "security-executor", "watcher", "researcher",
}


def verdict(tool_input: dict) -> str | None:
    sub = str(tool_input.get("subagent_type") or "").strip().lower()
    if sub in BARE_ROLES:
        return f"裸名 role「{sub}」不能直接派工，請改用 shoal:{sub}。"
    if sub.startswith("shoal:") and str(tool_input.get("model") or "").strip():
        return f"{sub} 是 named role，不指定 model；請拿掉 model 參數，由 role 自己的設定決定。"
    return None


def main() -> None:
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return
    tool_input = payload.get("tool_input") if isinstance(payload, dict) else None
    reason = verdict(tool_input) if isinstance(tool_input, dict) else None
    if reason:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse", "permissionDecision": "deny",
            "permissionDecisionReason": "agent-dispatch-guard: " + reason}}, ensure_ascii=False))


if __name__ == "__main__":
    main()
