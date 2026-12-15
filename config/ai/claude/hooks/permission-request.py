#!/usr/bin/env python3
"""PermissionRequest hook：Claude Code 準備跳權限對話框時，通過所有 PreToolUse guard 且不屬於關卡類的請求直接 allow，
關卡類 deny 並要求記成「阻塞：」，其餘（或任何例外、超過 3 秒）不輸出，交回一般對話框。

只處理 Bash 與 Edit / Write / MultiEdit / NotebookEdit；其他工具（AskUserQuestion、ExitPlanMode 等）一律不輸出。
流程：
1. 關卡類（R26）：force push、刪遠端 branch / tag、release / publish（shell_cmd.release_reason）、專案外的刪除（rm 等，
   cd 之後的相對路徑會跟著換；暫存目錄不算專案外）、bypass 旗標、改 settings 的權限設定。命中即 deny。
2. Bash：把同一份 payload 餵給 pre-bash.sh 與 push-receipt-guard.py（與 settings 的 PreToolUse Bash 清單一致，
   bash-write-tracker 只是記錄器不跑）；Edit 類跑 session-claim.sh pre。任一 guard 回 deny（或任何非 allow 的決定）就不 allow：
   ops-write-guard（production）與 secret-guard 的 deny 屬關卡類，回 deny 並要求記成阻塞；其他 guard 的 deny 不輸出。
3. 全部放行 -> allow。
每個決定（含不輸出與例外）追加一行 JSON 到 ${PERMISSION_REQUESTS_LOG:-~/.claude/state/permission-requests.jsonl}。
自身最多 3 秒（PERMISSION_REQUEST_BUDGET 可覆寫）；超時或例外不輸出，絕不默默 allow。hook timeout 到期時 Claude Code 會放行
PreToolUse，PermissionRequest 的 timeout 另設 5 秒，內部 3 秒先收手。
限制：不解析變數展開與 alias；pipe 到 xargs rm 之類無法判斷目標。
"""

from __future__ import annotations

import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

BUDGET = float(os.environ.get("PERMISSION_REQUEST_BUDGET") or 3.0)
LOG = os.environ.get("PERMISSION_REQUESTS_LOG") or os.path.expanduser(
    "~/.claude/state/permission-requests.jsonl"
)
PRE_BASH = os.environ.get("PERMREQ_PRE_BASH") or os.path.join(HERE, "pre-bash.sh")
PUSH_GUARD = os.environ.get("PERMREQ_PUSH_GUARD") or os.path.join(
    HERE, "push-receipt-guard.py"
)
SESSION_CLAIM = os.environ.get("PERMREQ_SESSION_CLAIM") or os.path.join(
    HERE, "session-claim.sh"
)

BASH_TOOLS = {"Bash"}
EDIT_TOOLS = {"Edit", "Write", "MultiEdit", "NotebookEdit"}
REMOVERS = {"rm", "rmdir", "shred", "unlink"}
PERM_KEYS = re.compile(
    r"defaultMode|\"permissions\"|permissions\.|\"allow\"|\"deny\"|\"ask\"|bypassPermissions|skipDangerous",
    re.I,
)
WRITE_HINT = re.compile(
    r">|\bsed\s+(?:-\w*i|--in-place)|\btee\b|\bmv\b|\bcp\b|\bsponge\b|\bopen\(|\bwrite|\bperl\s+-\w*i"
)
BYPASS_FLAG = re.compile(
    r"--(?:allow-)?dangerously-skip-permissions|--permission-mode[=\s]+bypassPermissions"
)
SETTINGS_JSON = re.compile(r"settings(?:\.local)?\.json")


class Fallback(Exception):
    """不輸出 decision，交回一般對話框。"""


def _alarm(_sig, _frm):
    raise TimeoutError("超過 %.1f 秒" % BUDGET)


def tmp_roots() -> list[str]:
    roots = [
        "/tmp",
        "/private/tmp",
        "/var/folders",
        "/private/var/folders",
        tempfile.gettempdir(),
    ]
    return [os.path.realpath(r) for r in roots] + roots


def under(path: str, roots: list[str]) -> bool:
    return any(path == r or path.startswith(r.rstrip("/") + "/") for r in roots)


ASSIGN = re.compile(
    r"""(?:^|[\s;&|(])(?:export\s+)?([A-Za-z_]\w*)=("?\$\(\s*mktemp\b[^)]*\)"?|`[^`]*`|"[^"]*"|'[^']*'|[^\s;&|)]*)"""
)


def assigned_vars(cmd: str) -> dict[str, str]:
    """同一指令內的變數賦值（R36）：mktemp 結果當成 temp 目錄底下的路徑，字面值照用，其餘不收（無法判斷）。"""
    out: dict[str, str] = {}
    for m in ASSIGN.finditer(cmd):
        name, val = m.group(1), m.group(2)
        if "mktemp" in val:
            if "$(" in val or "`" in val:
                ok = not re.search(r"(?:-p\b|--tmpdir|/)", re.sub(r"^.*?mktemp", "", val))
                if ok:
                    out[name] = os.path.join(tempfile.gettempdir(), "mktemp-var")
                else:
                    out.pop(name, None)
            continue
        val = val.strip("\"'")
        if "$(" in val or "`" in val:
            out.pop(name, None)
        else:
            out[name] = val
    return out


def resolve(word: str, cwd: str, env: dict[str, str] | None = None) -> str | None:
    """展開 ~ 與 $HOME / $TMPDIR 與同一指令內賦值的變數；還有其他變數或命令替換回傳 None（無法判斷）。"""
    home = os.path.expanduser("~")
    for k, v in (env or {}).items():
        word = word.replace("${%s}" % k, v).replace("$" + k, v)
    w = word.replace("${HOME}", home).replace("$HOME", home)
    w = w.replace("${TMPDIR}", tempfile.gettempdir()).replace(
        "$TMPDIR", tempfile.gettempdir()
    )
    if "$" in w or "`" in w:
        return None
    w = os.path.expanduser(w)
    return os.path.realpath(os.path.join(cwd, w))


def gate_git(rest: list[str]) -> str | None:
    pos = [w for w in rest if not w.startswith("-")]
    for w in rest:
        if w in ("--delete", "-d") or (
            w.startswith("-")
            and not w.startswith("--")
            and "d" in w[1:]
            and len(w) <= 3
        ):
            return "刪除遠端 branch 或 tag"
        if (
            w.startswith("--force")
            or w == "-f"
            or (w.startswith("-") and not w.startswith("--") and "f" in w[1:])
        ):
            return "force push"
    for w in pos[1:]:
        if w.startswith("+"):
            return "force push（+refspec）"
        if w.startswith(":"):
            return "刪除遠端 branch 或 tag"
    return None


def gate_bash(cmd: str, cwd: str) -> str | None:
    import shell_cmd

    why = shell_cmd.release_reason(cmd)
    if why:
        return "發版指令（%s）" % why
    if BYPASS_FLAG.search(cmd):
        return "改變權限模式（bypass 旗標）"
    if SETTINGS_JSON.search(cmd) and PERM_KEYS.search(cmd) and WRITE_HINT.search(cmd):
        return "修改 settings.json 的權限設定"
    env = assigned_vars(cmd)
    project = os.path.realpath(cwd or ".")
    safe = [project] + tmp_roots()
    cur = project
    for argv in shell_cmd.effective(cmd):
        head, args = argv[0], argv[1:]
        if head == "cd" and args:
            nxt = resolve(args[-1], cur, env)
            cur = nxt if nxt else cur
        elif head == "git":
            _, sub, rest = shell_cmd.git_parts(args)
            if sub == "push":
                why = gate_git(rest)
                if why:
                    return why
        elif head in REMOVERS or (head == "find" and "-delete" in args):
            if head == "find":
                targets = []
                for w in args:
                    if w.startswith(("-", "(", "!")):
                        break
                    targets.append(w)
            else:
                targets = [w for w in args if not w.startswith("-")]
            for t in targets:
                p = resolve(t, cur, env)
                if p is None or not under(p, safe):
                    return "專案外的刪除（%s %s）" % (head, t)
    return None


def gate_edit(tool_input: dict) -> str | None:
    path = tool_input.get("file_path") or tool_input.get("notebook_path") or ""
    base = os.path.basename(path)
    if base not in ("settings.json", "settings.local.json") or "claude" not in path:
        return None
    parts = [tool_input.get(k) or "" for k in ("content", "new_string", "old_string")]
    parts += [
        e.get("new_string", "") + e.get("old_string", "")
        for e in tool_input.get("edits") or []
    ]
    if PERM_KEYS.search("\n".join(str(p) for p in parts)):
        return "修改 settings.json 的權限設定"
    return None


def run_guards(cmds: list[list[str]], payload: str, deadline: float) -> list[dict]:
    """平行跑 guard，回傳各自解析後的 JSON（無輸出為 {}）。非零結束、逾時、無法解析都 raise Fallback。"""
    env = dict(os.environ)
    env.setdefault("PUSH_GUARD_BUDGET", "2.0")
    procs = [
        subprocess.Popen(
            c,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            env=env,
            text=True,
        )
        for c in cmds
    ]
    outs: list[dict] = []
    try:
        for p in procs:
            try:
                o, _ = p.communicate(
                    payload, timeout=max(0.1, deadline - time.monotonic())
                )
            except subprocess.TimeoutExpired:
                raise Fallback("guard 逾時")
            if p.returncode != 0:
                raise Fallback("guard 結束碼 %s" % p.returncode)
            if not o.strip():
                outs.append({})
                continue
            try:
                outs.append(json.loads(o))
            except ValueError:
                raise Fallback("guard 輸出無法解析")
    finally:
        for p in procs:
            if p.poll() is None:
                p.kill()
                p.wait()
    return outs


def guard_verdict(outs: list[dict]) -> tuple[str, str]:
    """-> (allow | gate | defer, 原因)。"""
    for o in outs:
        h = o.get("hookSpecificOutput") or {}
        d = h.get("permissionDecision")
        if d and d != "allow":
            r = str(h.get("permissionDecisionReason") or "")
            if d == "deny" and re.match(r"\s*(阻塞：)?\s*(ops-write-guard|secret-guard)", r):
                return "gate", re.sub(r"^\s*阻塞：", "", r)[:200]
            return "defer", "guard %s：%s" % (d, r[:120])
        if o.get("decision") in ("block", "deny"):
            return "defer", "guard block：%s" % str(o.get("reason") or "")[:120]
    return "allow", ""


def deny_message(why: str) -> str:
    return (
        "阻塞：%s。這類操作不由 agent 執行；請把它記成「阻塞：%s」留給 Miyago，"
        "然後繼續做其他範圍內的事，不要停下來等回覆。" % (why, why[:60])
    )


def log(rec: dict) -> None:
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")
    except OSError:
        pass


def decide(data: dict, deadline: float) -> tuple[str, str]:
    tool = data.get("tool_name") or ""
    ti = data.get("tool_input") or {}
    payload = json.dumps(data, ensure_ascii=False)
    if tool in BASH_TOOLS:
        why = gate_bash(ti.get("command") or "", data.get("cwd") or "")
        if why:
            return "deny", why
        cmds = [["bash", PRE_BASH], [sys.executable, PUSH_GUARD]]
    elif tool in EDIT_TOOLS:
        why = gate_edit(ti)
        if why:
            return "deny", why
        cmds = [["bash", SESSION_CLAIM, "pre"]]
    else:
        return "defer", "未處理的工具 %s" % tool
    verdict, reason = guard_verdict(run_guards(cmds, payload, deadline))
    if verdict == "gate":
        return "deny", reason
    return verdict, reason


def main() -> None:
    start = time.monotonic()
    data: dict = {}
    decision, reason = "defer", ""
    try:
        signal.signal(signal.SIGALRM, _alarm)
        signal.setitimer(signal.ITIMER_REAL, BUDGET)
        data = json.loads(sys.stdin.read())
        decision, reason = decide(data, start + BUDGET)
    except Fallback as e:
        decision, reason = "defer", "fallback：%s" % e
    except BaseException as e:  # noqa: BLE001  任何例外與逾時都不能變成 allow
        decision, reason = "error", "%s: %s" % (type(e).__name__, str(e)[:120])
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
    ti = data.get("tool_input") if isinstance(data, dict) else None
    ti = ti if isinstance(ti, dict) else {}
    head = str(
        ti.get("command") or ti.get("file_path") or ti.get("notebook_path") or ""
    )[:120]
    log(
        {
            "t": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            "tool": data.get("tool_name", "") if isinstance(data, dict) else "",
            "cmd": head,
            "decision": decision,
            "reason": reason,
            "session_id": data.get("session_id", "") if isinstance(data, dict) else "",
        }
    )
    if decision == "allow":
        out = {"behavior": "allow"}
    elif decision == "deny":
        out = {"behavior": "deny", "message": deny_message(reason)}
    else:
        return
    print(
        json.dumps(
            {
                "hookSpecificOutput": {
                    "hookEventName": "PermissionRequest",
                    "decision": out,
                }
            },
            ensure_ascii=False,
        )
    )


if __name__ == "__main__":
    main()
