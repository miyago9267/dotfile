#!/usr/bin/env python3
"""派工 state（multi-layer-dispatch R3、R4、R5）。

模式（參數）：
  start  SubagentStart：把新 agent_id 配對到同 subagent_type 最舊的未配對派工紀錄。
  stop   SubagentStop：移除該 agent 的紀錄，並把它在 transcript 內的改檔與驗證摘要寫進 session 層
         （completion-evidence-guard 讀 done 區塊，認得 executor 內部派 verifier 驗證過的改動）。
PreToolUse(Agent|Task) 由 agent-dispatch-guard.py 呼叫本檔的 admit()：放行才記錄，超過上限回 deny 理由。

state：~/.claude/state/dispatch/<session>.json（DISPATCH_STATE 可覆寫目錄）
  {"records": [{caller, tool_use_id, subagent_type, t, agent_id?}], "done": {agent_id: {...}}}
上限：同一 caller 6 個存活 child、整個 session 16 個存活 agent。per-caller 只算已配對的紀錄與 60 秒內尚在
等配對的紀錄；配對失敗的舊紀錄只算 session 總量。紀錄 30 分鐘後丟棄（背景 agent 若沒有 SubagentStop 也靠它清掉）。
state 讀寫失敗一律不擋（fail-open，避免卡死派工），錯誤一行寫進 <state>/errors.log。
"""

from __future__ import annotations

import fcntl
import importlib.util
import json
import os
import re
import sys
import time
from contextlib import contextmanager

TTL = 1800
DONE_TTL = 86400
PAIR_GRACE = 60
PER_CALLER = 6
PER_SESSION = 16
LOCK_WAIT = 1.0
MAX_TRANSCRIPT = 10 * 1024 * 1024


def state_dir() -> str:
    return os.environ.get("DISPATCH_STATE") or os.path.expanduser(
        "~/.claude/state/dispatch"
    )


def state_path(session: str) -> str:
    return os.path.join(state_dir(), re.sub(r"[^\w.-]", "_", session) + ".json")


def log_error(msg: str) -> None:
    try:
        os.makedirs(state_dir(), exist_ok=True)
        with open(os.path.join(state_dir(), "errors.log"), "a", encoding="utf-8") as fh:
            fh.write(f"{time.strftime('%F %T')} {msg}\n")
    except OSError:
        pass


def norm(sub: object) -> str:
    return str(sub or "").strip().lower().rsplit(":", 1)[-1]


@contextmanager
def locked(session: str):
    os.makedirs(state_dir(), exist_ok=True)
    fd = os.open(state_path(session) + ".lock", os.O_CREAT | os.O_RDWR, 0o600)
    try:
        end = time.time() + LOCK_WAIT
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if time.time() > end:
                    raise TimeoutError("state lock")
                time.sleep(0.02)
        yield
    finally:
        os.close(fd)


def load(session: str) -> dict:
    """讀 state；檔案不存在回空，內容壞掉記 log 並當成空（下一次寫入即自癒）。"""
    try:
        with open(state_path(session), encoding="utf-8") as fh:
            st = json.load(fh)
        if (
            not isinstance(st, dict)
            or not isinstance(st.get("records", []), list)
            or not isinstance(st.get("done", {}), dict)
        ):
            raise ValueError("shape")
        st.setdefault("records", [])
        st.setdefault("done", {})
        st["records"] = [
            r
            for r in st["records"]
            if isinstance(r, dict) and isinstance(r.get("t"), (int, float))
        ]
        return st
    except FileNotFoundError:
        return {"records": [], "done": {}}
    except Exception as e:
        log_error(f"{session}: state 壞掉（{type(e).__name__}），當成空處理")
        return {"records": [], "done": {}}


def save(session: str, st: dict, now: float) -> None:
    st["records"] = [r for r in st["records"] if now - r["t"] <= TTL]
    st["done"] = {
        k: v
        for k, v in st["done"].items()
        if isinstance(v, dict) and now - v.get("t", 0) <= DONE_TTL
    }
    path = state_path(session)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(st, fh, ensure_ascii=False)
    os.replace(tmp, path)


def admit(payload: dict) -> str | None:
    """PreToolUse(Agent|Task)：超過上限回 deny 理由，否則記錄這次派工並回 None。任何錯誤回 None。"""
    session = str(payload.get("session_id") or "")
    ti = (
        payload.get("tool_input") if isinstance(payload.get("tool_input"), dict) else {}
    )
    if not session:
        return None
    try:
        now = time.time()
        caller = str(payload.get("agent_id") or "main")
        with locked(session):
            st = load(session)
            live = [r for r in st["records"] if now - r["t"] <= TTL]
            mine = [
                r
                for r in live
                if r.get("caller") == caller
                and (r.get("agent_id") or now - r["t"] <= PAIR_GRACE)
            ]
            if len(mine) >= PER_CALLER:
                return (
                    f"你（{caller}）已有 {len(mine)} 個 subagent 還沒回報，同一個呼叫者最多 {PER_CALLER} 個並行。"
                    "等現有 subagent 回報再派，或把工作併進現有的 subagent。"
                )
            if len(live) >= PER_SESSION:
                return (
                    f"本 session 已有 {len(live)} 個 subagent 還沒回報，上限 {PER_SESSION} 個。"
                    "等現有 subagent 回報再派，或把工作併進現有的 subagent。"
                )
            st["records"] = live + [
                {
                    "caller": caller,
                    "tool_use_id": str(payload.get("tool_use_id") or ""),
                    "subagent_type": norm(ti.get("subagent_type")) or "general-purpose",  # 省略時 harness 預設，SubagentStart 以此型別回報
                    "t": now,
                }
            ]
            save(session, st, now)
    except Exception as e:
        log_error(f"{session}: admit 失敗 {type(e).__name__}: {e}")
    return None


def start(payload: dict) -> None:
    session, agent_id = (
        str(payload.get("session_id") or ""),
        str(payload.get("agent_id") or ""),
    )
    if not session or not agent_id:
        return
    now = time.time()
    with locked(session):
        st = load(session)
        want = norm(payload.get("agent_type"))
        for r in sorted(st["records"], key=lambda r: r["t"]):
            if (
                not r.get("agent_id")
                and r.get("subagent_type") == want
                and now - r["t"] <= TTL
            ):
                r["agent_id"] = agent_id
                break
        save(session, st, now)


def load_sibling(filename: str):
    here = os.path.dirname(os.path.abspath(__file__))
    spec = importlib.util.spec_from_file_location(
        filename.replace("-", "_").removesuffix(".py"), os.path.join(here, filename)
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def summarize(session: str, path: str, done: dict) -> dict:
    """讀 child 的 transcript，回傳 {wrote: [目標], verified: bool}。驗證只認成功的指令（tool_result 沒有 is_error）。"""
    ev = load_sibling("completion-evidence-guard.py")
    if os.path.getsize(path) > MAX_TRANSCRIPT:
        raise ValueError("transcript 過大")
    entries: list[dict] = []
    failed: set[str] = set()
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if not isinstance(e, dict):
                continue
            entries.append(e)
            c = (e.get("message") or {}).get("content")
            if e.get("type") == "user" and isinstance(c, list):
                failed.update(
                    str(b.get("tool_use_id"))
                    for b in c
                    if isinstance(b, dict)
                    and b.get("type") == "tool_result"
                    and b.get("is_error")
                )
    last_edit, last_verify, targets, _ = ev.classify(
        entries, ev.load_bash_writes(session), done, failed
    )
    return {
        "wrote": list(dict.fromkeys(targets))[-10:],
        "verified": last_edit < 0 or last_verify > last_edit,
    }


def stop(payload: dict) -> None:
    session, agent_id = (
        str(payload.get("session_id") or ""),
        str(payload.get("agent_id") or ""),
    )
    if not session or not agent_id:
        return
    path = str(payload.get("agent_transcript_path") or "")
    summary = None
    if path:
        try:
            summary = summarize(session, path, load(session)["done"])
        except Exception as e:
            log_error(f"{session}: {agent_id} 摘要失敗 {type(e).__name__}: {e}")
    now = time.time()
    with locked(session):
        st = load(session)
        mine = [r for r in st["records"] if r.get("agent_id") == agent_id]
        st["records"] = [r for r in st["records"] if r.get("agent_id") != agent_id]
        if summary is None:
            st["done"].pop(agent_id, None)  # 摘要失敗時不沿用上一次 Stop 的驗證結果
        else:
            prev = st["done"].get(agent_id) or {}
            tuid = (
                (mine[0].get("tool_use_id") if mine else None)
                or prev.get("tool_use_id")
                or ""
            )
            st["done"][agent_id] = {
                **summary,
                "agent_type": norm(payload.get("agent_type")),
                "tool_use_id": tuid,
                "t": now,
            }
        save(session, st, now)


def main() -> None:
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    try:
        payload = json.load(sys.stdin)
        if isinstance(payload, dict):
            {"start": start, "stop": stop}.get(mode, lambda p: None)(payload)
    except Exception as e:
        log_error(f"{mode}: {type(e).__name__}: {e}")


if __name__ == "__main__":
    main()
