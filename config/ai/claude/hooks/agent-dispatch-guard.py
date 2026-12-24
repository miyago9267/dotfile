#!/usr/bin/env python3
"""PreToolUse(Agent|Task) hook：shoal role 一律以 shoal:<role> 派工，且 shoal role 不指定 model。

- subagent_type 是裸名（scout、applier、executor 等 shoal role 名稱）→ deny，要求改成 shoal:<name>。
- subagent_type 以 shoal: 開頭且帶 model → deny，要求拿掉 model。
- prompt 有英文段落、日文段落或簡體字 → deny，要求改用台灣繁體中文（R15；main 與 subagent 派工都適用，偵測沿用 zh-tw-guard）。
- neon、codex 先前在本 session 回報過 NEON_UNAVAILABLE / CODEX_UNAVAILABLE → 同一個 subagent_type 再派一律 deny，
  訊息指出 fallback role（R16）。記錄由 PostToolUse(Agent|Task) 模式（參數 post）寫進
  ~/.claude/state/agent-unavailable/<session>.json。
- 通過上面檢查後呼叫 dispatch-state.py 的 admit()：同一 caller 6 個、整個 session 16 個存活 subagent 時 deny（R4），
  否則記錄這次派工（R3）。
輸入無法解析時視為沒有這次派工要檢查，不輸出。
"""
from __future__ import annotations

import importlib.util
import json
import os
import re
import sys

BARE_ROLES = {
    "scout", "applier", "executor", "verifier", "plan-critic",
    "security-reviewer", "security-executor", "watcher", "researcher",
}


UNAVAILABLE = {"NEON_UNAVAILABLE": "neon", "CODEX_UNAVAILABLE": "codex"}
FALLBACK = {
    "neon": "改派 shoal:verifier（review、驗證）、shoal:researcher（研究）、shoal:plan-critic（Plan 第二意見）或 shoal:scout（讀檔摘要），依用途擇一",
    "codex": "改派 shoal:executor",
}


def state_path(session: str) -> str:
    safe = re.sub(r"[^\w.-]", "_", session or "unknown")
    return os.path.expanduser(f"~/.claude/state/agent-unavailable/{safe}.json")


def load_unavailable(session: str) -> list[str]:
    try:
        with open(state_path(session), encoding="utf-8") as f:
            d = json.load(f)
        return [x for x in d if x in FALLBACK] if isinstance(d, list) else []
    except Exception:
        return []


def record_unavailable(payload: dict) -> None:
    ti = payload.get("tool_input") if isinstance(payload.get("tool_input"), dict) else {}
    sub = str(ti.get("subagent_type") or "").strip().lower().rsplit(":", 1)[-1]
    text = json.dumps(payload.get("tool_response"), ensure_ascii=False)
    hit = next((v for k, v in UNAVAILABLE.items() if k in text), None)
    if hit is None or sub != hit:
        return
    session = str(payload.get("session_id") or "unknown")
    names = load_unavailable(session)
    if hit in names:
        return
    path = state_path(session)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(names + [hit], f)
    os.replace(tmp, path)


def prompt_language(prompt: str) -> str | None:
    here = os.path.dirname(os.path.abspath(__file__))
    spec = importlib.util.spec_from_file_location("zh_tw_guard", os.path.join(here, "zh-tw-guard.py"))
    zh = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(zh)
    found = zh.find_problem(prompt)
    return f"{found[0]}（{found[1]}）" if found else None


def verdict(tool_input: dict, session: str = "") -> str | None:
    sub = str(tool_input.get("subagent_type") or "").strip().lower()
    if sub in BARE_ROLES:
        return f"裸名 role「{sub}」不能直接派工，請改用 shoal:{sub}。"
    if sub.startswith("shoal:") and str(tool_input.get("model") or "").strip():
        return f"{sub} 是 named role，不指定 model；請拿掉 model 參數，由 role 自己的設定決定。"
    base = sub.rsplit(":", 1)[-1]
    if base in FALLBACK and base in load_unavailable(session):
        return f"{base} 本 session 已回報 {base.upper()}_UNAVAILABLE（這台沒有對應 CLI），不再派它。{FALLBACK[base]}。"
    prompt = tool_input.get("prompt")
    if isinstance(prompt, str):
        try:
            bad = prompt_language(prompt)
        except Exception:
            bad = None
        if bad:
            return f"派工 prompt 的語言不合規：{bad}。用台灣繁體中文重寫 brief（commands、paths、識別字可保留英文），再派一次。"
    return None


def main() -> None:
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return
    if not isinstance(payload, dict):
        return
    if len(sys.argv) > 1 and sys.argv[1] == "post":
        try:
            record_unavailable(payload)
        except Exception:
            pass
        return
    tool_input = payload.get("tool_input")
    reason = verdict(tool_input, str(payload.get("session_id") or "")) if isinstance(tool_input, dict) else None
    if reason is None and isinstance(tool_input, dict):
        try:  # R3、R4：放行才記錄派工；超過並行上限 deny；state 出錯由 admit 自己放行
            here = os.path.dirname(os.path.abspath(__file__))
            spec = importlib.util.spec_from_file_location("dispatch_state", os.path.join(here, "dispatch-state.py"))
            ds = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(ds)
            reason = ds.admit(payload)
        except Exception:
            reason = None
    if reason:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse", "permissionDecision": "deny",
            "permissionDecisionReason": "agent-dispatch-guard: " + reason}}, ensure_ascii=False))


if __name__ == "__main__":
    main()
