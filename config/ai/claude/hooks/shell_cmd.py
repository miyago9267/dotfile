#!/usr/bin/env python3
"""shell 指令的輕量解析與 release / git add 判定，供 release-guard.sh、git-add-guard.sh 共用。

effective(cmd) 回傳每個「實際執行的指令」的 argv（引號與反斜線已還原）：
- 以 ; & | 換行 ( ) 切段，略過 heredoc 內文與註解；$( )、反引號、雙引號內的 $( ) 遞迴展開。
- 略過開頭的 VAR=val、if/then/do、time/env/nohup/command/exec/timeout/xargs 等前綴；
  指令名取 basename（/usr/bin/git、\\git 都視為 git）。
- bash|sh|zsh -c "<字串>"、eval 遞迴展開內層字串。
限制：變數展開、動態組字、alias 與 docker/ssh 等遠端包裝無法判斷。

CLI：python3 shell_cmd.py {release|gitadd|argv}，指令從 stdin 讀；release / gitadd 有問題時印出原因，
沒有則無輸出；argv 印出 JSON（測試用）。內部出錯 exit 3，呼叫端應視為 deny。
"""

from __future__ import annotations

import fnmatch
import json
import re
import sys

ASSIGN = re.compile(r"[A-Za-z_]\w*=")
KEYWORDS = {
    "if",
    "then",
    "elif",
    "else",
    "do",
    "while",
    "until",
    "!",
    "{",
    "}",
    "fi",
    "done",
    "esac",
}
# 前綴指令 -> 會吃下一個參數的選項
WRAPPERS = {
    "time": set(),
    "nohup": set(),
    "command": set(),
    "builtin": set(),
    "setsid": set(),
    "caffeinate": set(),
    "exec": {"-a"},
    "env": {"-u", "-C", "-S"},
    "nice": {"-n"},
    "ionice": {"-c", "-n", "-p"},
    "timeout": {"-s", "-k"},
    "stdbuf": set(),
    "sudo": {"-u", "-g", "-h", "-p", "-C", "-D", "-r", "-t", "-U"},
    "xargs": {"-n", "-I", "-L", "-P", "-d", "-E", "-s", "-a"},
}
SHELLS = {"bash", "sh", "zsh", "dash", "ksh"}
MAX_DEPTH = 6
HEREDOC = re.compile(r"<<-?[ \t]*(['\"]?)([A-Za-z_]\w*)\1")


def _match_paren(s: str, i: int) -> int:
    """i 是 $( 之後的位置；回傳對應 ) 的位置，找不到回傳 len(s)。"""
    depth, n = 1, len(s)
    while i < n:
        c = s[i]
        if c == "\\":
            i += 2
            continue
        if c == "'":
            j = s.find("'", i + 1)
            i = n if j < 0 else j + 1
            continue
        if c == '"':
            i += 1
            while i < n and s[i] != '"':
                i += 2 if s[i] == "\\" else 1
            i += 1
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return n


def _match_tick(s: str, i: int) -> int:
    n = len(s)
    while i < n and s[i] != "`":
        i += 2 if s[i] == "\\" else 1
    return min(i, n)


def parse(s: str, depth: int = 0) -> list[list[str]]:
    cmds: list[list[str]] = []
    words: list[str] = []
    cur: list[str] = []
    have = False
    heredocs: list[str] = []
    i, n = 0, len(s)

    def nested(inner: str) -> None:
        if depth < MAX_DEPTH:
            cmds.extend(parse(inner, depth + 1))

    def end_word() -> None:
        nonlocal have, cur
        if have:
            words.append("".join(cur))
        cur, have = [], False

    def end_cmd() -> None:
        nonlocal words
        end_word()
        if words:
            cmds.append(words)
        words = []

    while i < n:
        c = s[i]
        if c == "\\":
            if i + 1 < n and s[i + 1] == "\n":
                i += 2
                continue
            if i + 1 < n:
                cur.append(s[i + 1])
                have = True
            i += 2
        elif c == "'":
            j = s.find("'", i + 1)
            j = n if j < 0 else j
            cur.append(s[i + 1 : j])
            have = True
            i = j + 1
        elif c == '"':
            have = True
            i += 1
            while i < n and s[i] != '"':
                d = s[i]
                if d == "\\" and i + 1 < n:
                    if s[i + 1] in '$`"\\':
                        cur.append(s[i + 1])
                    elif s[i + 1] != "\n":
                        cur.append(d + s[i + 1])
                    i += 2
                elif d == "$" and s.startswith("(", i + 1):
                    j = _match_paren(s, i + 2)
                    nested(s[i + 2 : j])
                    cur.append("$x")
                    i = j + 1
                elif d == "`":
                    j = _match_tick(s, i + 1)
                    nested(s[i + 1 : j])
                    cur.append("$x")
                    i = j + 1
                else:
                    cur.append(d)
                    i += 1
            i += 1
        elif c == "$" and s.startswith("(", i + 1):
            j = _match_paren(s, i + 2)
            nested(s[i + 2 : j])
            cur.append("$x")
            have = True
            i = j + 1
        elif c == "`":
            j = _match_tick(s, i + 1)
            nested(s[i + 1 : j])
            cur.append("$x")
            have = True
            i = j + 1
        elif c == "#" and not have:
            j = s.find("\n", i)
            i = n if j < 0 else j
        elif c == "<" and s.startswith("<<", i) and not s.startswith("<<<", i):
            m = HEREDOC.match(s, i)
            if m:
                heredocs.append(m.group(2))
                i = m.end()
            else:
                cur.append(c)
                have = True
                i += 1
        elif c == "\n":
            end_cmd()
            i += 1
            for tag in heredocs:
                while i < n:
                    j = s.find("\n", i)
                    line = s[i : n if j < 0 else j]
                    i = n if j < 0 else j + 1
                    if line.strip() == tag:
                        break
            heredocs = []
        elif c in ";&|()":
            end_cmd()
            i += 1
        elif c in " \t":
            end_word()
            i += 1
        else:
            cur.append(c)
            have = True
            i += 1
    end_cmd()
    return cmds


def _base(w: str) -> str:
    return w.rsplit("/", 1)[-1] if "/" in w else w


def _unwrap(argv: list[str], depth: int) -> list[list[str]]:
    a = argv
    while a:
        w = a[0]
        b = _base(w)
        if ASSIGN.match(w) or b in KEYWORDS:
            a = a[1:]
        elif b in WRAPPERS:
            takes, a = WRAPPERS[b], a[1:]
            while a and a[0].startswith("-"):
                a = a[2:] if a[0] in takes else a[1:]
            if b == "timeout" and a:
                a = a[1:]
        else:
            break
    if not a:
        return []
    a = [_base(a[0])] + a[1:]
    if depth < MAX_DEPTH:
        if a[0] in SHELLS:
            for k in range(1, len(a)):
                w = a[k]
                if not w.startswith("-"):
                    break
                if not w.startswith("--") and "c" in w:
                    return [a] + effective(
                        a[k + 1] if k + 1 < len(a) else "", depth + 1
                    )
        elif a[0] == "eval":
            return [a] + effective(" ".join(a[1:]), depth + 1)
    return [a]


def effective(cmd: str, depth: int = 0) -> list[list[str]]:
    out: list[list[str]] = []
    for argv in parse(cmd, depth):
        out.extend(_unwrap(argv, depth))
    return out


def git_parts(args: list[str]) -> tuple[list[str], str, list[str]]:
    """git 之後的參數 -> (-C 目錄們, 子指令, 子指令參數)。"""
    dirs: list[str] = []
    i = 0
    while i < len(args) and args[i].startswith("-"):
        w = args[i]
        if w in (
            "-C",
            "-c",
            "--git-dir",
            "--work-tree",
            "--namespace",
            "--super-prefix",
            "--config-env",
        ):
            if w == "-C" and i + 1 < len(args):
                dirs.append(args[i + 1])
            i += 2
        else:
            i += 1
    return dirs, (args[i] if i < len(args) else ""), args[i + 1 :]


def _api_release_post(args: list[str]) -> bool:
    if not any(
        re.search(r"(^|/)releases/?$", w.split("?")[0])
        for w in args
        if not w.startswith("-")
    ):
        return False
    method = ""
    for k, w in enumerate(args):
        if w in ("-X", "--method") and k + 1 < len(args):
            method = args[k + 1]
        elif w.startswith("--method="):
            method = w[9:]
        elif w.startswith("-X") and len(w) > 2:
            method = w[2:]
    if method:
        return method.upper() == "POST"
    # gh api 帶欄位參數時預設就是 POST
    return any(
        w in ("-f", "-F", "--field", "--raw-field", "--input")
        or w.startswith(("--field=", "--raw-field=", "--input="))
        for w in args
    )


def release_reason(cmd: str) -> str | None:
    for argv in effective(cmd):
        head, args = argv[0], argv[1:]
        pos = [w for w in args if not w.startswith("-")]
        if head == "gh":
            if pos[:1] == ["release"] and "create" in pos[1:3]:
                return "gh release create"
            if pos[:1] == ["api"] and _api_release_post(args):
                return "gh api releases POST"
        elif head in ("npm", "pnpm", "bun", "cargo", "yarn"):
            if "publish" in (args[: args.index("--")] if "--" in args else args):
                return f"{head} publish"
        elif head == "twine":
            if "upload" in pos:
                return "twine upload"
        elif head == "git":
            _, sub, rest = git_parts(args)
            if sub == "push" and ("--tags" in rest or "--mirror" in rest):
                return "git push --tags/--mirror"
    return None


def _has_ai(path: str) -> bool:
    for comp in path.split("/"):
        if comp == ".ai":
            return True
        if (
            comp.startswith(".")
            and re.search(r"[*?\[]", comp)
            and fnmatch.fnmatchcase(".ai", comp)
        ):
            return True
    return False


COMMIT_ARG_FLAGS = {
    "--message",
    "--file",
    "--reuse-message",
    "--reedit-message",
    "--author",
    "--date",
    "--template",
    "--fixup",
    "--squash",
    "--cleanup",
    "--gpg-sign",
}


def _paths(sub: str, rest: list[str]) -> tuple[list[str], bool]:
    """回傳 (路徑參數, 是否 stage 全部：--all / -A / -u / .)。"""
    paths: list[str] = []
    wide = False
    after_dd = False
    i = 0
    while i < len(rest):
        w = rest[i]
        i += 1
        if after_dd or not w.startswith("-"):
            paths.append(w)
            wide = wide or (sub == "add" and w in (".", "./", "-A"))
        elif w == "--":
            after_dd = True
        elif w.startswith("--"):
            if sub == "add" and w in ("--all", "--update"):
                wide = True
            elif sub == "commit" and w in COMMIT_ARG_FLAGS:
                i += 1
        elif sub == "add":
            wide = wide or "A" in w[1:] or "u" in w[1:]
        else:
            k = next((p for p, ch in enumerate(w) if p and ch in "mFCct"), 0)
            if k and k == len(w) - 1:
                i += 1
    return paths, wide


def gitadd_reason(cmd: str) -> str | None:
    in_ai = False
    for argv in effective(cmd):
        head, args = argv[0], argv[1:]
        if head in ("cd", "pushd"):
            tgt = next((w for w in args if not w.startswith("-")), "~")
            if _has_ai(tgt):
                in_ai = True
            elif tgt.startswith(("/", "~", "..")):
                in_ai = False
        elif head == "git":
            dirs, sub, rest = git_parts(args)
            if sub not in ("add", "commit"):
                continue
            paths, wide = _paths(sub, rest)
            if wide:
                return (
                    "use explicit paths instead of git add . or git add -A / --all / -u"
                )
            if any(_has_ai(p) for p in paths + dirs) or (in_ai and paths):
                return ".ai/ is gitignored session state and must not be staged or committed"
    return None


def main() -> None:
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    cmd = sys.stdin.read()
    if mode == "release":
        r = release_reason(cmd)
    elif mode == "gitadd":
        r = gitadd_reason(cmd)
    elif mode == "argv":
        print(json.dumps(effective(cmd), ensure_ascii=False))
        return
    else:
        sys.exit(2)
    if r:
        print(r)


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except BaseException:
        sys.exit(3)
