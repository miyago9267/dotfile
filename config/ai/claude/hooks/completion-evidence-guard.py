#!/usr/bin/env python3
"""Stop hook：本回合改過程式檔，之後卻沒有任何驗證動作就停下時，擋下並要求補驗證。

只看 transcript 結構，不解析回覆散文（唯一例外：回覆第一行以「阻塞：」開頭視為已說明）。
本回合 = 最後一則真正 user 訊息（不是 tool_result）之後的條目。
改檔事件：Edit / Write / MultiEdit / NotebookEdit，或可寫入角色的 Agent；
背景 Agent 真正改完檔是在 task-notification 抵達時（以 user 訊息進 transcript、開啟新回合；或以 queued_command 附件插在回合中，不開新回合），
所以 status 為 completed 且描述帶 shoal lane 前綴（[fast: / [complex: / [rigorous:）的 notification 也算改檔事件。
驗證事件：Bash 指令符合 VERIFY_CMD，或 Agent 為 shoal:verifier / shoal:watcher；tool_result 帶 is_error（失敗或被擋下）的不算。
R5：可寫入 Agent 的 child 停止時，dispatch-state.py 把它內部的改檔與成功驗證摘要寫進 session state；
摘要顯示改過檔且最後驗證晚於最後改檔，這個 Agent 算驗證，否則仍算改檔（沒有摘要＝原行為）。
Bash 改檔不解析指令：bash-write-tracker.py 比對 Bash 前後的 git 工作區，把有變的路徑記進
<state>/<session_id>/writes.jsonl，tool_use_id 對得上的 Bash 呼叫算改檔事件（路徑全是 .md/.txt 不算；
該 Bash 本身符合 VERIFY_CMD 時以驗證優先）。
背景啟動（Agent 的 tool_result 是 Async agent launched）本身不算改檔；改檔事實在完成通知抵達的回合才判斷：
有 child 摘要（task-id 或 tool-use-id 對得上）→ 改檔且驗證過、或沒改檔都放行（只擔保該 role 自己的改動，不蓋掉 main 先前未驗證的改檔），改檔沒驗證才算改檔並點出檔案；
沒有摘要 → 通知 result 宣稱已推送（..main -> main）或測試全過，且宣稱的 repo 工作區乾淨（git status --porcelain 為空）才放行，否則算改檔。
最後一次改檔晚於最後一次驗證（或沒有驗證）→ exit 2。只改 .md / .txt 的回合放行。
re-entry（stop_hook_active）放行；回覆以「阻塞：」加至少 6 個字的原因開頭放行。
transcript 讀不到或解析出錯時擋一次，說明無法驗證（fail closed）；重試時 re-entry 放行。stdin 本身壞掉無從判斷是否 re-entry，放行。
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from collections.abc import Iterable, Iterator

EDIT_TOOLS = {"Edit", "Write", "MultiEdit", "NotebookEdit"}
WRITER_AGENTS = {"shoal:applier", "shoal:executor", "shoal:security-executor", "general-purpose", "claude", "fork"}
VERIFIER_AGENTS = {"shoal:verifier", "shoal:watcher"}
DOC_SUFFIXES = (".md", ".txt")
_RUNNER = r"(?:(?:bash|sh|zsh|python3?)\s+(?:-\S+\s+)*)?"
VERIFY_CMD = re.compile(
    r"(?:"
    r"pytest|py\.test|go\s+(?:test|vet|build)|bun\s+(?:test|run\s+(?:test|lint|typecheck|build|check))|"
    r"(?:npm|pnpm|yarn)\s+(?:run\s+)?(?:test|lint|typecheck|build|check)|npx\s+(?:tsc|vitest|jest|eslint)|"
    r"tsc|vitest|jest|eslint|ruff|mypy|pyright|flake8|shellcheck|shfmt|cargo\s+(?:test|check|clippy|build)|make\s+(?:test|check|lint|build)|"
    r"python3?\s+-m\s+(?:pytest|unittest|py_compile)|bash\s+-n|zsh\s+-n|jq\s+-e|"
    r"(?:bash|sh|zsh)\s+\S*tests?/\S*|"
    + _RUNNER + r"(?:\S*run-all\.sh|\S*run_tests\.py|\S*rules_audit\.py|\S*mutation_gate\.sh|\S*check\.sh)|"
    r"(?:terraform|tofu)\s+(?:validate|plan)|yamllint|helm\s+(?:lint|template)|actionlint|hadolint|kubectl\b[^;&|]*--dry-run\S*"
    r")(?:\s|$)"
)
_HEREDOC = re.compile(r"<<-?[ \t]*(['\"]?)(\w+)\1[^\n]*\n(.*?)\n[ \t]*\2(?=\n|$)", re.S)
_SEGMENT = re.compile(r"[^;&|()\n]+")
_PREFIX = re.compile(
    r"\s+|[A-Za-z_]\w*=\S*\s+|(?:time|env|nohup|command|exec|if|then|elif|do|while|until|!|\{)\s+|"
    r"(?:uv|poetry|pipenv)\s+run\s+|timeout\s+\S+\s+"
)


def _mask(cmd: str) -> tuple[str, str]:
    """回傳 (去 heredoc 內容, 再去引號內容)；被遮的字元換成 x，長度不變，偏移與原字串對齊。"""
    out = list(cmd)
    for m in _HEREDOC.finditer(cmd):
        for i in range(m.start(3), m.end(3)):
            out[i] = "x"
    cmd = "".join(out)
    heredoc_masked = cmd
    i, n = 0, len(cmd)
    while i < n:
        c = cmd[i]
        if c == "\\":
            i += 2
            continue
        if c in "'\"":
            j = i + 1
            while j < n and cmd[j] != c:
                j += 2 if (c == '"' and cmd[j] == "\\") else 1
            for k in range(i + 1, min(j, n)):
                out[k] = "x"
            i = j + 1
            continue
        i += 1
    return heredoc_masked, "".join(out)


def verify_offset(cmd: str) -> int | None:
    """回傳驗證指令在 cmd 中的起點；只認在指令位置（開頭或 ; & | ( 換行之後，可略過環境變數、time、env 等）
    執行的驗證，heredoc 與引號內的提及不算。沒有則回傳 None。"""
    plain, masked = _mask(cmd)
    for seg in _SEGMENT.finditer(masked):
        pos, end = seg.start(), seg.end()
        while pos < end:
            m = _PREFIX.match(masked, pos, end)
            if not m:
                break
            pos = m.end()
        if pos < end and VERIFY_CMD.match(plain, pos, end):
            return pos
    return None


NOTIFY_STATUS = re.compile(r"<status>\s*completed\s*</status>")
NOTIFY_WRITER = re.compile(r'<summary>\s*Agent\s+"(\[(?:fast|complex|rigorous):.*)"[^"]*</summary>', re.S)
NOTIFY_SUMMARY = re.compile(r'<summary>\s*Agent\s+"(.*?)"[^"]*</summary>', re.S)
NOTIFY_TASK = re.compile(r"<task-id>\s*(\S+?)\s*</task-id>")
NOTIFY_TOOL = re.compile(r"<tool-use-id>\s*(\S+?)\s*</tool-use-id>")
NOTIFY_RESULT = re.compile(r"<result>(.*?)</result>", re.S)
ASYNC_LAUNCHED = re.compile(r"Async agent launched")
PUSH_CLAIM = re.compile(r"[0-9a-f]{7,}\.\.[0-9a-f]{7,}\s+\S+\s+->\s+\S+|已推送|已經推送|\bpushed\b", re.I)
TEST_CLAIM = re.compile(r"(?:run-all|測試|tests?\b)[^\n]{0,30}(?:全過|全數通過|全部通過|通過|all\s+pass(?:ed)?|\bpass(?:ed)?\b)", re.I)
PATH_IN_TEXT = re.compile(r"(?:~|/(?:Users|home|private|tmp|var|opt|mnt))/[\w./@+-]+")
BLOCKED = re.compile(r"\A\s*\**阻塞[:：][\s*]*\S[^\n]{5,}")


def real_user(entry: dict) -> bool:
    if entry.get("type") != "user" or entry.get("isMeta"):
        return False
    content = (entry.get("message") or {}).get("content")
    if isinstance(content, str):
        return bool(content.strip())
    if isinstance(content, list):
        return any(isinstance(b, dict) and b.get("type") == "text" for b in content) and not any(
            isinstance(b, dict) and b.get("type") == "tool_result" for b in content
        )
    return False


def notification(entry: dict) -> dict | None:
    """completed 的 Agent task-notification → {desc, writer, task_id, tool_use_id, result, cwd}，否則 None。
    通知有兩種形式：user 訊息，或 queued_command 附件。writer：描述帶 shoal lane 前綴，沒有摘要時才用它判斷。"""
    att = entry.get("attachment")
    if entry.get("type") == "user":
        content = (entry.get("message") or {}).get("content")
    elif entry.get("type") == "attachment" and isinstance(att, dict) and att.get("type") == "queued_command" and att.get("commandMode") == "task-notification":
        content = att.get("prompt")
    else:
        return None
    if isinstance(content, list):
        content = "".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")
    if not isinstance(content, str) or not content.lstrip().startswith("<task-notification>") or not NOTIFY_STATUS.search(content):
        return None
    pick = lambda rx: (m.group(1) if (m := rx.search(content)) else "")
    return {
        "desc": pick(NOTIFY_SUMMARY), "writer": bool(NOTIFY_WRITER.search(content)),
        "task_id": pick(NOTIFY_TASK), "tool_use_id": pick(NOTIFY_TOOL), "result": pick(NOTIFY_RESULT),
        "cwd": str(entry.get("cwd") or ""),
    }


def unique_notifications(entries: Iterable[dict]) -> Iterator[dict]:
    """濾掉重複送達的同一則完成通知（附件與 user 條目各一次）。
    以 task-id 加 result 比對：同一個 agent 續跑後會以相同 task-id 再通知一次，那是新的完成，要保留。"""
    seen: set[tuple[str, str]] = set()
    for entry in entries:
        n = notification(entry)
        if n and n["task_id"]:
            key = (n["task_id"], n["result"])
            if key in seen:
                continue
            seen.add(key)
        yield entry


def notification_writer(entry: dict) -> str | None:
    """completed 的可寫入 Agent task-notification → 回傳 Agent 描述，否則 None。"""
    n = notification(entry)
    return n["desc"] if n and n["writer"] else None


def _git_clean(d: str) -> bool | None:
    """d 所在 repo 的工作區是否乾淨；不是 repo 或逾時回傳 None。"""
    try:
        top = subprocess.run(["git", "-C", d, "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=1)
        if top.returncode != 0 or not top.stdout.strip():
            return None
        st = subprocess.run(["git", "-C", top.stdout.strip(), "status", "--porcelain"], capture_output=True, text=True, timeout=2)
        return st.returncode == 0 and not st.stdout.strip()
    except Exception:
        return None


def claim_clean(n: dict) -> bool:
    """沒有 child 摘要時的保守判斷：result 宣稱已推送或測試全過，且宣稱的 repo（result 內的路徑，沒有就用通知的 cwd）
    工作區全都乾淨。找不到任何可檢查的 repo 算不乾淨。"""
    text = n["result"]
    if not (PUSH_CLAIM.search(text) or TEST_CLAIM.search(text)):
        return False
    dirs: list[str] = []
    for raw in PATH_IN_TEXT.findall(text):
        p = os.path.expanduser(raw).rstrip(".")
        while p and p != "/" and not os.path.isdir(p):
            p = os.path.dirname(p)
        if p and p != "/":
            dirs.append(p)
    if not dirs and n["cwd"]:
        dirs.append(n["cwd"])
    results = [_git_clean(d) for d in dict.fromkeys(dirs)]
    results = [r for r in results if r is not None]
    return bool(results) and all(results)


def _main_entries(lines: Iterable[str]) -> Iterator[dict]:
    for line in lines:
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if isinstance(entry, dict) and not entry.get("isSidechain"):
            yield entry


def load_turn(path: str) -> list[dict]:
    turn: list[dict] = []
    with open(path, encoding="utf-8") as fh:
        for entry in unique_notifications(_main_entries(fh)):
            if real_user(entry):
                turn = [entry] if notification(entry) else []
            else:
                turn.append(entry)
    return turn


def failed_ids(entries: list[dict]) -> set[str]:
    """tool_result 帶 is_error（指令失敗或被 hook 擋下）的 tool_use_id。"""
    out: set[str] = set()
    for entry in entries:
        content = (entry.get("message") or {}).get("content")
        if entry.get("type") == "user" and isinstance(content, list):
            out.update(str(b.get("tool_use_id")) for b in content if isinstance(b, dict) and b.get("type") == "tool_result" and b.get("is_error"))
    return out


def load_bash_writes(session: str) -> dict[str, list[str]]:
    """讀 tracker 的 writes.jsonl → {tool_use_id: 非文件路徑}；讀不到回空。
    其他 agent 的 Bash 時間窗與這次重疊時，兩邊都有的路徑不算這次的（並行誤判）。"""
    base = os.environ.get("BASH_WRITE_STATE") or os.path.expanduser("~/.claude/state/bash-write")
    rows: list[dict] = []
    try:
        with open(os.path.join(base, session, "writes.jsonl"), encoding="utf-8") as fh:
            for line in fh:
                try:
                    row = json.loads(line)
                    row["paths"], row["tool_use_id"]
                    rows.append(row)
                except (ValueError, KeyError, TypeError):
                    continue
    except OSError:
        pass
    out: dict[str, list[str]] = {}
    for row in rows:
        mine = row.get("agent")
        theirs: set[str] = set()
        for o in rows:
            if o.get("agent") != mine and o.get("repo") == row.get("repo") and o.get("t0", 0) <= row.get("t1", 0) and row.get("t0", 0) <= o.get("t1", 0):
                theirs.update(o["paths"])
        code = [p for p in row["paths"] if not p.lower().endswith(DOC_SUFFIXES) and p not in theirs]
        if code:
            out[row["tool_use_id"]] = code
    return out


AGENT_ID = re.compile(r"agentId:\s*([0-9a-zA-Z]+)")


def load_children(session: str) -> dict:
    """讀 dispatch-state.py 在 SubagentStop 寫的 child 摘要 {agent_id: {wrote, verified, tool_use_id}}；讀不到回空。"""
    base = os.environ.get("DISPATCH_STATE") or os.path.expanduser("~/.claude/state/dispatch")
    try:
        with open(os.path.join(base, re.sub(r"[^\w.-]", "_", session) + ".json"), encoding="utf-8") as fh:
            done = json.load(fh).get("done")
        return done if isinstance(done, dict) else {}
    except Exception:
        return {}


def tool_agent_ids(turn: list[dict]) -> dict[str, str]:
    """Agent 呼叫的 tool_result 文字帶 agentId，回傳 {tool_use_id: agent_id}。"""
    out: dict[str, str] = {}
    for entry in turn:
        content = (entry.get("message") or {}).get("content")
        if entry.get("type") != "user" or not isinstance(content, list):
            continue
        for b in content:
            if isinstance(b, dict) and b.get("type") == "tool_result":
                inner = b.get("content")
                text = inner if isinstance(inner, str) else "".join(x.get("text", "") for x in inner if isinstance(x, dict)) if isinstance(inner, list) else ""
                ids = AGENT_ID.findall(text)
                if ids:
                    out[str(b.get("tool_use_id"))] = ids[-1]
    return out


def async_launched(turn: list[dict]) -> set[str]:
    """tool_result 是 Async agent launched 的 Agent 呼叫（背景啟動，child 還在自己的 worktree 作業）。"""
    out: set[str] = set()
    for entry in turn:
        content = (entry.get("message") or {}).get("content")
        if entry.get("type") != "user" or not isinstance(content, list):
            continue
        for b in content:
            if isinstance(b, dict) and b.get("type") == "tool_result":
                inner = b.get("content")
                text = inner if isinstance(inner, str) else "".join(x.get("text", "") for x in inner if isinstance(x, dict)) if isinstance(inner, list) else ""
                if ASYNC_LAUNCHED.search(text):
                    out.add(str(b.get("tool_use_id")))
    return out


def child_summary(children: dict, tool_use_id: object, agent_ids: dict[str, str]) -> dict | None:
    s = children.get(agent_ids.get(str(tool_use_id), ""))
    if not isinstance(s, dict):
        s = next((v for v in children.values() if isinstance(v, dict) and v.get("tool_use_id") == tool_use_id), None)
    return s


def classify(turn: list[dict], bash_writes: dict[str, list[str]] | None = None, children: dict | None = None,
             failed: set[str] | None = None) -> tuple[int, int, list[str], bool]:
    """回傳 (最後改檔序號, 最後驗證序號, 改過的非文件目標, 是否有可寫入 Agent)。序號 -1 = 沒有。
    children：child 的摘要（R5）；可寫入 Agent 的摘要顯示改過檔且驗證過，算驗證而不是改檔。
    failed：失敗的 tool_use_id，其中的 Bash 與 verifier／watcher 驗證不算；由 failed_ids 取得，child 摘要與主流程都要傳。
    背景 Agent 的完成通知最多算改檔，不算驗證：它只擔保該 Agent 自己的改動。"""
    bash_writes = bash_writes or {}
    children = children or {}
    failed = failed or set()
    agent_ids = tool_agent_ids(turn) if children else {}
    async_ids = async_launched(turn)
    last_edit = last_verify = -1
    targets: list[str] = []
    seq = 0
    for entry in unique_notifications(turn):
        n = notification(entry)
        if n is not None:
            seq += 1
            summ = children.get(n["task_id"]) or next((v for v in children.values() if isinstance(v, dict) and n["tool_use_id"] and v.get("tool_use_id") == n["tool_use_id"]), None)
            if isinstance(summ, dict):
                if summ.get("wrote") and not summ.get("verified"):
                    last_edit = seq
                    targets.append(f"背景 Agent({n['desc']}) 內部改了 {'、'.join(map(str, summ['wrote'][:3]))} 但沒有驗證")
            elif n["writer"] and not claim_clean(n):
                last_edit = seq
                targets.append(f"背景 Agent({n['desc']})")
            continue
        content = (entry.get("message") or {}).get("content")
        if entry.get("type") != "assistant" or not isinstance(content, list):
            continue
        for b in content:
            if not isinstance(b, dict) or b.get("type") != "tool_use":
                continue
            seq += 1
            name, inp = b.get("name"), b.get("input") or {}
            if name in EDIT_TOOLS:
                path = str(inp.get("file_path") or inp.get("notebook_path") or "")
                if not path.lower().endswith(DOC_SUFFIXES):
                    last_edit = seq
                    targets.append(path or name)
            elif name == "Agent":
                sub = inp.get("subagent_type") or ""
                if sub in WRITER_AGENTS and b.get("id") in async_ids:
                    continue
                if sub in WRITER_AGENTS:
                    s = child_summary(children, b.get("id"), agent_ids)
                    if s and s.get("wrote") and s.get("verified"):
                        targets.append(f"Agent({sub})（內部已驗證）")  # 只擔保自己的改動，不蓋掉其他未驗證的改檔
                    else:
                        last_edit = seq
                        targets.append(f"Agent({sub})" + (f" 內部改了 {'、'.join(map(str, s['wrote'][:3]))} 但沒有驗證" if s and s.get("wrote") else ""))
                elif sub in VERIFIER_AGENTS:
                    if b.get("id") not in failed:
                        last_verify = seq
            elif name == "Bash":
                if verify_offset(str(inp.get("command") or "")) is not None and b.get("id") not in failed:
                    last_verify = seq
                elif b.get("id") in bash_writes:
                    last_edit = seq
                    targets.append("Bash 改了 " + "、".join(bash_writes[b["id"]][:3]))
    return last_edit, last_verify, targets, bool(targets)


def cannot_verify(why: str) -> None:
    sys.stderr.write(
        f"completion-evidence-guard 讀不到或解析不了本回合的 transcript（{why}），無法確認改過的程式檔有沒有驗證。\n"
        "請確認改檔之後有跑過驗證並在回覆說明；真的做不到就用「阻塞：<確切原因>」開頭再停。這個提醒只擋一次，重試會放行。\n"
    )
    sys.exit(2)


def main() -> None:
    try:
        payload = json.load(sys.stdin)
    except Exception:
        return
    if payload.get("stop_hook_active"):
        return
    if BLOCKED.match(payload.get("last_assistant_message") or ""):
        return
    try:
        path = payload.get("transcript_path")
        if not path:
            raise FileNotFoundError("沒有 transcript_path")
        session = payload.get("session_id") or os.path.splitext(os.path.basename(path))[0]
        turn, writes, children = load_turn(path), load_bash_writes(str(session)), load_children(str(session))
        failed = failed_ids(turn)
        last_edit, last_verify, targets, _ = classify(turn, writes, children, failed)
        blocked = last_edit >= 0 and last_verify <= last_edit
        verify_failed = False
        if blocked and failed:
            edit, verify, _, _ = classify(turn, writes, children)
            verify_failed = edit < 0 or verify > edit
    except Exception as e:
        cannot_verify(type(e).__name__)
    if not blocked:
        return
    shown = list(dict.fromkeys(targets))[-5:]
    if verify_failed:
        sys.stderr.write(
            "改檔後的驗證沒有成功（失敗或被擋下）。修好重跑；確認是既有失敗就在回覆寫明哪幾項紅、為什麼，再停。最後改的檔案："
            + "、".join(shown) + "\n"
        )
        sys.exit(2)
    sys.stderr.write(
        "本回合改過程式檔但之後沒有驗證，不能直接收尾。最後改的檔案："
        + "、".join(shown)
        + "\n擇一處理，不要解釋這條提醒：\n"
        "1. 現在在改完之後跑對應的驗證：該模組的測試（bash tests/…、pytest、go test、bun test）、"
        "lint / 型別檢查 / build（shellcheck、tsc、jq -e），或派 shoal:verifier。\n"
        "2. 真的跑不了就用「阻塞：<確切原因>」開頭寫清楚再停。\n"
    )
    sys.exit(2)


if __name__ == "__main__":
    main()
