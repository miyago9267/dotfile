#!/usr/bin/env python3
"""Stop hook：本回合改過程式檔，之後卻沒有任何驗證動作就停下時，擋下並要求補驗證。

只看 transcript 結構，不解析回覆散文（唯一例外：回覆第一行以「阻塞：」開頭視為已說明）。
本回合 = 最後一則真正 user 訊息（不是 tool_result）之後的條目。
改檔事件：Edit / Write / MultiEdit / NotebookEdit，或可寫入角色的 Agent；
背景 Agent 真正改完檔是在 task-notification（以 user 訊息進 transcript、開啟新回合）抵達時，
所以 status 為 completed 且描述帶 shoal lane 前綴（[fast: / [complex: / [rigorous:）的 notification 也算改檔事件。
驗證事件：Bash 指令符合 VERIFY_CMD，或 Agent 為 shoal:verifier / shoal:watcher。
最後一次改檔晚於最後一次驗證（或沒有驗證）→ exit 2。只改 .md / .txt 的回合放行。
re-entry、解析失敗、沒有 transcript 一律放行（fail open）。
"""
from __future__ import annotations

import json
import re
import sys

EDIT_TOOLS = {"Edit", "Write", "MultiEdit", "NotebookEdit"}
WRITER_AGENTS = {"shoal:applier", "shoal:executor", "shoal:security-executor", "general-purpose", "claude", "fork"}
VERIFIER_AGENTS = {"shoal:verifier", "shoal:watcher"}
DOC_SUFFIXES = (".md", ".txt")
VERIFY_CMD = re.compile(
    r"(^|[\s;&|(])("
    r"pytest|py\.test|go\s+(test|vet|build)|bun\s+(test|run\s+(test|lint|typecheck|build|check))|"
    r"(npm|pnpm|yarn)\s+(run\s+)?(test|lint|typecheck|build|check)|npx\s+(tsc|vitest|jest|eslint)|"
    r"tsc|vitest|jest|eslint|ruff|mypy|pyright|flake8|shellcheck|shfmt|cargo\s+(test|check|clippy|build)|make\s+(test|check|lint|build)|"
    r"python3?\s+-m\s+(pytest|unittest|py_compile)|bash\s+-n|zsh\s+-n|jq\s+-e|"
    r"(bash|sh|zsh)\s+\S*tests?/\S*|\S*run-all\.sh|\S*rules_audit\.py|\S*mutation_gate\.sh|\S*check\.sh"
    r")(\s|$|;|&|\|)"
)
NOTIFY_STATUS = re.compile(r"<status>\s*completed\s*</status>")
NOTIFY_WRITER = re.compile(r'<summary>\s*Agent\s+"(\[(?:fast|complex|rigorous):.*)"[^"]*</summary>', re.S)
BLOCKED = re.compile(r"\A\s*\**阻塞[:：]")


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


def notification_writer(entry: dict) -> str | None:
    """completed 的可寫入 Agent task-notification → 回傳 Agent 描述，否則 None。"""
    if entry.get("type") != "user":
        return None
    content = (entry.get("message") or {}).get("content")
    if isinstance(content, list):
        content = "".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")
    if not isinstance(content, str) or not content.lstrip().startswith("<task-notification>"):
        return None
    m = NOTIFY_WRITER.search(content)
    return m.group(1) if m and NOTIFY_STATUS.search(content) else None


def load_turn(path: str) -> list[dict]:
    turn: list[dict] = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if not isinstance(entry, dict) or entry.get("isSidechain"):
                continue
            if real_user(entry):
                turn = [entry] if notification_writer(entry) else []
            else:
                turn.append(entry)
    return turn


def classify(turn: list[dict]) -> tuple[int, int, list[str], bool]:
    """回傳 (最後改檔序號, 最後驗證序號, 改過的非文件目標, 是否有可寫入 Agent)。序號 -1 = 沒有。"""
    last_edit = last_verify = -1
    targets: list[str] = []
    seq = 0
    for entry in turn:
        desc = notification_writer(entry)
        if desc is not None:
            seq += 1
            last_edit = seq
            targets.append(f"背景 Agent({desc})")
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
                if sub in WRITER_AGENTS:
                    last_edit = seq
                    targets.append(f"Agent({sub})")
                elif sub in VERIFIER_AGENTS:
                    last_verify = seq
            elif name == "Bash" and VERIFY_CMD.search(str(inp.get("command") or "")):
                last_verify = seq
    return last_edit, last_verify, targets, bool(targets)


def main() -> None:
    try:
        payload = json.load(sys.stdin)
        if payload.get("stop_hook_active"):
            return
        path = payload.get("transcript_path")
        if not path:
            return
        if BLOCKED.match(payload.get("last_assistant_message") or ""):
            return
        last_edit, last_verify, targets, _ = classify(load_turn(path))
    except Exception:
        return
    if last_edit < 0 or last_verify > last_edit:
        return
    shown = list(dict.fromkeys(targets))[-5:]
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
