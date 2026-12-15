#!/usr/bin/env python3
"""PreToolUse(Bash) 的指令規則（SPEC R12、R13、R14、codex-agy-routing R3），由 cmd-rules-guard.sh 呼叫。

用法：python3 cmd_rules.py <background 0|1>，指令從 stdin 讀；違規時印一行原因，沒有則無輸出。
- R12：`agent-secret run NAME --` 後面接會把 secret 印出來的指令（echo、printf、env、printenv、set、export、declare、tee、
  輸出 redirect，或 bash -c / sh -c / eval 的字串內有這些）。
- R13：agent-secret put|rm|delete|set。
- R14：背景指令只由 sleep、tail -f、watch、sleep 迴圈組成，或前景只有 sleep 且總長 10 秒以上。
- codex R3：裸的 `codex exec`（shell alias 會偷加 bypass）、`codex exec` 帶 --dangerously-bypass-approvals-and-sandbox、sandbox danger-full-access，或實作類
  （--sandbox workspace-write）的 --cd 不在 scratchpad 的 worktree。
解析交給 shell_cmd.effective()；內部出錯 exit 3，呼叫端放行（這三條不是安全邊界）。
"""
from __future__ import annotations

import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import shell_cmd  # noqa: E402

LEAK = {"echo", "printf", "printenv", "set", "export", "declare", "tee"}
SECRET_BIN = {"agent-secret", "agent-secret2"}
MUTATE = {"put", "rm", "delete", "set"}
REDIRECT = re.compile(r"^[0-9]*>>?(?!&)\S*$|^[0-9]*>\|")
LOOP_OK = {"true", ":", "[", "[[", "test", "sleep"}
SLEEP_FG_LIMIT = 10
UNITS = {"": 1, "s": 1, "m": 60, "h": 3600, "d": 86400}


def _has_redirect(words: list[str]) -> bool:
    for i, w in enumerate(words):
        if not REDIRECT.match(w):
            continue
        if re.fullmatch(r"[0-9]*>>?", w) and i == len(words) - 1:
            continue  # 2>&1 被 & 切段後留下的 "2>"
        return True
    return False


def _leaks(rest: list[str]) -> str | None:
    if not rest:
        return None
    head = shell_cmd._base(rest[0])
    if head in LEAK or (head == "env" and len(rest) == 1):
        return head
    if _has_redirect(rest):
        return "輸出 redirect"
    for argv in shell_cmd._unwrap(rest, 0):
        if shell_cmd._base(argv[0]) in LEAK or _has_redirect(argv):
            return shell_cmd._base(argv[0]) if shell_cmd._base(argv[0]) in LEAK else "輸出 redirect"
    for argv in shell_cmd.effective(" ".join(rest)):
        if argv and shell_cmd._base(argv[0]) in LEAK:
            return shell_cmd._base(argv[0])
    return None


def secret_reason(argvs: list[list[str]]) -> str | None:
    for a in argvs:
        if a[0] not in SECRET_BIN or len(a) < 2:
            continue
        if a[1] in MUTATE:
            return (
                f"R13 {a[0]} {a[1]} 會改動 secret 存放內容，由 Miyago 明確要求時才做。"
                "若本回合使用者 prompt 明確要求，請告知使用者自己在終端機執行該指令；否則把它記成「阻塞：需要 Miyago 執行 "
                f"{a[0]} {a[1]}」，繼續做其他範圍內的事"
            )
        if a[1] == "run" and "--" in a:
            leak = _leaks(a[a.index("--") + 1 :])
            if leak:
                return (
                    f"R12 agent-secret run 後面接 {leak} 會把 secret 值印進輸出。"
                    "改成讓被注入的程式自己使用（例如 agent-secret run NAME -- glab mr list），不要輸出環境變數；"
                    "只想確認名稱存在用 agent-secret list"
                )
    return None


def _seconds(args: list[str]) -> float | None:
    total = 0.0
    for w in args:
        m = re.fullmatch(r"(\d+(?:\.\d+)?)([smhd]?)", w)
        if not m:
            return None
        total += float(m.group(1)) * UNITS[m.group(2)]
    return total if args else None


def wait_reason(argvs: list[list[str]], background: bool) -> str | None:
    if not argvs:
        return None
    how = (
        "改用 ScheduleWakeup 排下次醒來（等 CI 用 gh run watch 或 cicd-watch），或現在先做其他範圍內的事"
    )
    if background:
        for a in argvs:
            tail_f = a[0] == "tail" and any(w in ("-f", "-F", "--follow") or re.fullmatch(r"-[a-zA-Z]*[fF][a-zA-Z0-9]*", w) for w in a[1:])
            if not (a[0] in LOOP_OK or a[0] == "watch" or tail_f):
                return None
        return "R14 背景指令只有 sleep、tail -f、watch 或空轉迴圈，等於只為了等待開著的背景 shell。" + how
    if all(a[0] == "sleep" for a in argvs):
        secs = sum(_seconds(a[1:]) or 0 for a in argvs)
        if secs >= SLEEP_FG_LIMIT:
            return f"R14 前景只有 sleep {secs:g} 秒（門檻 {SLEEP_FG_LIMIT} 秒）。" + how
    return None


SCRATCH = re.compile(r"^(?:/private)?/tmp/|/scratchpad/|^/var/folders/|^/private/var/folders/")


def _opt(args: list[str], long: str, short: str | None = None) -> str | None:
    """取 `--long V`、`--long=V`、`-s V` 的 V；沒有回 None。"""
    for i, w in enumerate(args):
        if w == long or (short and w == short):
            return args[i + 1] if i + 1 < len(args) else ""
        if w.startswith(long + "="):
            return w.split("=", 1)[1]
    return None


BARE_CODEX = re.compile(r"(?:^|[;&|(\n])\s*(?:[A-Za-z_]\w*=\S*\s+)*codex\s+(?:\S+\s+)*?exec\b")


def codex_reason(argvs: list[list[str]], cmd: str = "") -> str | None:
    if BARE_CODEX.search(cmd):
        return (
            "codex-R3 裸的 codex 在這台 shell 是 alias，會自動加上 --dangerously-bypass-approvals-and-sandbox 而繞過 sandbox。"
            "改寫成 command codex exec ...（或 /opt/homebrew/bin/codex exec ...），並照 codex.md 帶 --sandbox 與 --cd"
        )
    for a in argvs:
        if shell_cmd._base(a[0]) != "codex" or "exec" not in a[1:]:
            continue
        args = a[1:]
        how = (
            "實作改走 scratchpad 下的 git worktree：codex exec -m gpt-6.3-astra --sandbox workspace-write "
            "--cd <scratchpad 內的 worktree 絕對路徑> ...，跑完回傳 git -C <worktree> diff 由 Claude role 套用；"
            "審查類改用 --sandbox read-only"
        )
        if "--dangerously-bypass-approvals-and-sandbox" in args:
            return "codex-R3 codex exec 不得帶 --dangerously-bypass-approvals-and-sandbox（Claude 的 guard 看不到 codex 內部動作）。" + how
        sandbox = _opt(args, "--sandbox", "-s")
        if "danger-full-access" in (sandbox or "") or any(
            "danger-full-access" in w for w in args if "sandbox_mode" in w
        ):
            return "codex-R3 codex exec 不得使用 danger-full-access sandbox。" + how
        if sandbox == "workspace-write":
            cd = _opt(args, "--cd", "-C")
            if cd is not None and not SCRATCH.search(cd.rstrip("/") + "/"):
                return f"codex-R3 實作類 codex exec 的 --cd（{cd}）不在 scratchpad 的 worktree 內。" + how
    return None


def main() -> None:
    cmd = sys.stdin.read()
    background = len(sys.argv) > 1 and sys.argv[1] == "1"
    argvs = [a for a in shell_cmd.effective(cmd) if a]
    why = secret_reason(argvs) or codex_reason(argvs, cmd) or wait_reason(argvs, background)
    if why:
        print(why)


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except BaseException:
        sys.exit(3)
