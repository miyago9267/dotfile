#!/usr/bin/env python3
"""shell 指令的輕量解析與 release / git add 判定，供 release-guard.sh、git-add-guard.sh 共用。

effective(cmd) 回傳每個「實際執行的指令」的 argv（引號與反斜線已還原）：
- 以 ; & | 換行 ( ) 切段，略過 heredoc 內文與註解；$( )、反引號、雙引號內的 $( ) 遞迴展開。
- 略過開頭的 VAR=val、if/then/do、time/env/nohup/command/exec/timeout/xargs 等前綴；
  指令名取 basename（/usr/bin/git、\\git 都視為 git）。
- bash|sh|zsh -c "<字串>"、eval 遞迴展開內層字串。
限制：變數展開、動態組字、alias 與 docker/ssh 等遠端包裝無法判斷；包在不透明執行（管線接 shell、ssh、
python -c、npx、find -exec 等）裡又出現發版關鍵字時，一律當發版擋下（見 _opaque_reason）。

CLI：python3 shell_cmd.py {release|gitadd|argv|rm|destructive}，指令從 stdin 讀；release / gitadd 有問題時印出原因，
沒有則無輸出；argv 印出 JSON（測試用），rm 印出 rm 呼叫，destructive 印出需檢查的刪除操作。內部出錯 exit 3，呼叫端應視為 deny。
"""

from __future__ import annotations

import fnmatch
import json
import posixpath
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


_XARGS: set[int] = set()  # 經過 xargs 前綴的 argv（id）


def _unwrap(argv: list[str], depth: int) -> list[list[str]]:
    a = argv
    via_xargs = False
    while a:
        w = a[0]
        b = _base(w)
        if ASSIGN.match(w) or b in KEYWORDS:
            a = a[1:]
        elif b in WRAPPERS:
            takes, a = WRAPPERS[b], a[1:]
            via_xargs = via_xargs or b == "xargs"
            while a and a[0].startswith("-"):
                a = a[2:] if a[0] in takes else a[1:]
            if b == "timeout" and a:
                a = a[1:]
        else:
            break
    if not a:
        return []
    a = [_base(a[0])] + a[1:]
    if via_xargs:
        _XARGS.add(id(a))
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


def _is_opt(w: str, full: str, minlen: int) -> bool:
    """git 接受唯一前綴的長選項：w 是 full 的前綴且至少 minlen 個字元。"""
    return len(w) >= minlen and full.startswith(w)


def _push_bulk(rest: list[str]) -> bool:
    """push 會一次送出所有 tag 或整個 mirror：--tags、--mirror（含唯一前綴）與 refs/tags/ 萬用字元 refspec。"""
    for w in rest:
        if w == "--":
            break
        if w.startswith("--"):
            if _is_opt(w, "--tags", 4) or _is_opt(w, "--mirror", 3):
                return True
        elif not w.startswith("-") and re.search(r"refs/tags/.*[*?\[]", w):
            return True
    return False


KEYWORD = re.compile(
    r"\b(?:npm|pnpm|yarn|bun|cargo)\b[^\n]{0,200}?\bpublish\b"
    r"|\btwine\b[^\n]{0,200}?\bupload\b"
    r"|\bgh\b[^\n]{0,200}?\brelease\b[^\n]{0,200}?\bcreate\b"
    r"|\bpush\b[^\n]{0,200}?--(?:ta(?:gs?)?|m(?:i(?:r(?:r(?:or?)?)?)?)?)\b"
)
_SH = r"(?:bash|sh|zsh|dash|ksh)"
_AT = r"(?:(?<=^)|(?<=[\s;&|(/]))"  # 指令名前面不是 . 或字母，.sh 檔名不算
PIPE_SHELL = re.compile(r"\|&?\s*(?:sudo\s+)?" + _AT + r"(?:busybox\s+)?" + _SH + r"\b(?![\w./-])")
FEED_SHELL = re.compile(_AT + _SH + r"\b(?![\w./-])[^\n;|&]*(?:<<|<\()")
SOURCE_SUB = re.compile(r"(?:^|[\s;&|(])(?:source|\.)\s+<\(")
BASE64_SHELL = re.compile(r"\bbase64\b[^\n;&]*?(?:\s-[dD]\b|--decode)[^\n;&]*\|\s*(?:sudo\s+)?" + _AT + _SH + r"\b")
INLINE_FLAGS = {  # 直譯器 -> 後面接程式碼字串的短旗標
    "python": "c",
    "node": "ep",
    "ruby": "e",
    "perl": "eE",
}
EXEC_HEADS = {"ssh", "npx", "bunx", "pnpx"}


def _mask_quotes(s: str) -> str:
    """引號內與反斜線跳脫的字元換成 x，讓 | 或 shell 名只在真的是語法時比對得到。"""
    out: list[str] = []
    i, n = 0, len(s)
    while i < n:
        c = s[i]
        if c == "\\":
            out.append("xx" if i + 1 < n and s[i + 1] != "\n" else "x")
            i += 2
        elif c in "'\"":
            j = i + 1
            while j < n and s[j] != c:
                j += 2 if c == '"' and s[j] == "\\" else 1
            out.append("x" + "x" * (min(j, n) - i - 1) + "x")
            i = j + 1
        else:
            out.append(c)
            i += 1
    return "".join(out)[:n]


def _inline_interp(head: str, args: list[str]) -> bool:
    key = re.sub(r"[\d.]+$", "", head)
    flags = INLINE_FLAGS.get(key)
    if not flags:
        return False
    for w in args:
        if not w.startswith("-"):
            return False
        if w.startswith("--"):
            if w in ("--eval", "--print", "--exec") or w.startswith("--eval="):
                return True
        elif any(ch in flags for ch in w[1:]):
            return True
    return False


def _opaque_reason(cmd: str) -> str | None:
    """內容看不到的執行器 + 整段字串出現發版關鍵字 -> 擋。git commit -m "npm publish" 這類不是執行器，不受影響。"""
    kind = None
    masked = _mask_quotes(cmd)
    if BASE64_SHELL.search(masked):
        return "base64 解碼後交給 shell（內容看不到）；包在不透明執行裡的發版指令一律擋；發版請使用者自己執行"
    if PIPE_SHELL.search(masked):
        kind = "管線接 shell"
    elif FEED_SHELL.search(masked) or SOURCE_SUB.search(masked):
        kind = "heredoc、here-string 或 <( ) 餵給 shell"
    else:
        for argv in parse(cmd):
            if any(_base(w) == "env" for w in argv[:3]) and any(
                w == "--split-string" or (w.startswith("-S") and len(w) >= 2) for w in argv[1:]
            ):
                kind = "env -S"
                break
        else:
            for argv in effective(cmd):
                head, args = argv[0], argv[1:]
                pos = [w for w in args if not w.startswith("-")]
                if _inline_interp(head, args):
                    kind = f"{head} 內嵌程式碼"
                elif head in EXEC_HEADS:
                    kind = head
                elif head in ("npm", "pnpm", "yarn") and pos[:1] in (["exec"], ["dlx"]):
                    kind = f"{head} {pos[0]}"
                elif head == "find" and any(
                    w in ("-exec", "-execdir", "-ok", "-okdir") for w in args
                ):
                    kind = "find -exec"
                if kind:
                    break
    if kind and KEYWORD.search(cmd):
        return f"{kind} 內含發版關鍵字；包在不透明執行裡的發版指令一律擋；發版請使用者自己執行"
    return None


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
            if sub == "push" and _push_bulk(rest):
                return "git push --tags/--mirror"
    return _opaque_reason(cmd)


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


GLOB_ONLY = re.compile(r"(?:[./*?]|\[[^]]*\])+")
REDIRECT = re.compile(r"\d*[<>]+")


def _broad_path(path: str) -> bool:
    return (
        path.startswith((":", "~"))
        or any(ch in path for ch in "$`{<>")
        or GLOB_ONLY.fullmatch(posixpath.normpath(path)) is not None
    )


def _drop_redirects(words: list[str]) -> list[str]:
    out: list[str] = []
    it = iter(words)
    for w in it:
        m = REDIRECT.match(w)
        if not m:
            out.append(w)
        elif m.end() == len(w):
            next(it, None)
    return out


def _paths(sub: str, rest: list[str]) -> tuple[list[str], bool]:
    """回傳 (路徑參數, 是否 stage 全部：-u / . / 沒有搭配明確路徑的 -A、--all)。"""
    paths: list[str] = []
    wide = False
    add_all = False
    after_dd = False
    i = 0
    while i < len(rest):
        w = rest[i]
        i += 1
        if after_dd or not w.startswith("-"):
            paths.append(w)
            wide = wide or (
                sub == "add" and w in (".", "./", "-A", ":/", ":(top)", ":(top).")
            )
        elif w == "--":
            after_dd = True
        elif w.startswith("--"):
            if sub == "add" and w == "--all":
                add_all = True
            elif sub == "add" and w == "--update":
                wide = True
            elif sub == "add" and w in ("--chmod", "--pathspec-from-file"):
                i += 1
            elif sub == "commit" and w in COMMIT_ARG_FLAGS:
                i += 1
        elif sub == "add":
            add_all = add_all or "A" in w[1:]
            wide = wide or "u" in w[1:]
        else:
            k = next((p for p, ch in enumerate(w) if p and ch in "mFCct"), 0)
            if k and k == len(w) - 1:
                i += 1
    if add_all:
        explicit = _drop_redirects(paths)
        wide = wide or not explicit or any(map(_broad_path, explicit))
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


def _file_args(argv: list[str]) -> tuple[bool, list[str]]:
    recursive, targets = False, []
    args = iter(argv[1:])
    for w in args:
        if w == "--":
            targets.extend(args)
            break
        if not w.startswith("-") or w == "-":
            targets.append(w)
        elif argv[0] == "rm":
            recursive |= w == "--recursive" or (not w.startswith("--") and any(c in w for c in "rR"))
        elif w in ("--iterations", "--size", "--random-source") or re.fullmatch(r"-[fuvxz]*[ns]", w):
            next(args, None)
    return recursive, targets


def _find_roots(args: list[str]) -> list[str]:
    roots = []
    words = iter(args)
    for w in words:
        if not roots and (w in ("--", "-D") or re.fullmatch(r"-([EHLPXdsx]+|O\d+)", w)):
            if w == "-D":
                next(words, None)
            continue
        if w == "-f":
            roots.append(next(words, ""))
        elif w.startswith("-") or w in ("!", "("):
            break
        else:
            roots.append(w)
    else:
        return []
    while True:
        if w == "-delete":
            return roots or ["."]
        if w in ("-name", "-iname", "-path", "-ipath", "-regex", "-iregex", "-lname", "-ilname"):
            next(words, None)
        elif w in ("-exec", "-execdir", "-ok", "-okdir"):
            for arg in words:
                if arg in (";", "+"):
                    break
        w = next(words, None)
        if w is None:
            return []


def _forced_clean(args: list[str]) -> bool:
    _, sub, rest = git_parts(args)
    if sub != "clean":
        return False
    force = ignored = False
    words = iter(rest)
    for w in words:
        if w == "--":
            break
        if w == "--dry-run":
            return False
        if w == "--force":
            force = True
        elif w == "--exclude":
            next(words, None)
        elif w.startswith("-") and not w.startswith("--"):
            flags, exclude, pattern = w[1:].partition("e")
            if exclude and not pattern:
                next(words, None)
            if "n" in flags:
                return False
            force |= "f" in flags
            ignored |= "x" in flags or "X" in flags
    return force and ignored


def rm_calls(cmd: str, *, destructive: bool = False) -> list[dict]:
    """預設回傳所有 rm 呼叫。destructive 模式只回傳需要檢查的刪除操作。"""
    _XARGS.clear()
    out = []
    for argv in effective(cmd):
        tool = argv[0]
        via_xargs = id(argv) in _XARGS
        if tool == "rm":
            rec, targets = _file_args(argv)
            if not destructive:
                out.append({"rec": rec, "xargs": via_xargs, "targets": targets})
                continue
            if not rec:
                continue
            tool = "rm -rf"
        elif not destructive:
            continue
        elif tool == "shred":
            _, targets = _file_args(argv)
        elif tool == "find" and "-delete" in argv:
            targets = _find_roots(argv[1:])
            if not targets:
                continue
            tool = "find -delete"
        elif tool == "git" and _forced_clean(argv[1:]):
            out.append({"tool": "git clean"})
            continue
        else:
            continue
        out.append({"tool": tool, "xargs": via_xargs, "targets": targets})
    return out


def main() -> None:
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    cmd = sys.stdin.read()
    if mode == "release":
        r = release_reason(cmd)
    elif mode == "gitadd":
        r = gitadd_reason(cmd)
    elif mode in ("rm", "destructive"):
        print(json.dumps(rm_calls(cmd, destructive=mode == "destructive"), ensure_ascii=False))
        return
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
