#!/usr/bin/env python3
"""rules_audit：常駐規則文字與 config/ai/rules/registry.json 的對照稽核（只用 stdlib）。

檢查項：
  1. 常駐文字的每個 bullet 都在 registry（以 text_sha 比對），registry 沒有失效的 text_sha。
  2. layer 為 block / test 的規則與 hook：enforcer 檔案存在且被 settings.json / pre-bash.sh 引用，test 檔案存在。
  3. settings.json 註冊（含 pre-bash.sh source）的每個 hook 都在 registry。
  4. 行內破例 `rule-exception: <id> reason=<…> expires=<YYYY-MM-DD> approver=<…>` 欄位齊全、未過期、id 存在。
  5. 常駐文字總位元組數不得超過 text_budget_bytes（只降不升的棘輪）。

text_sha：bullet 文字（不含開頭的 "- "，含續行），合併連續空白並去頭尾後 sha256 的前 12 碼。
用法：python3 -I rules_audit.py [--root DIR] [--staged | --rev COMMIT]；有錯誤時每行一項（含修法）並 exit 1。
--staged：所有輸入（常駐文字、registry、settings、pre-bash、enforcer / test 存在性、rule-exception 掃描）
都以 git index 為準，不看工作區（pre-commit 用，避免別的 session 未提交的修改擋下無關提交）。
--rev：同 --staged，但全部從指定 commit 的 tree 讀（pre-push 用；補 pre-commit 稽核 index 與實際寫入 tree 之間的競態）。
"""
import argparse
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys

RESIDENT = [
    "config/ai/AGENTS.md",
    "config/ai/claude/AGENTS.md",
    "config/ai/memories/MEMORY.md",
    "config/ai/personal-model/PROFILE.md",
    "config/ai/personas/claude.md",
]
REGISTRY = "config/ai/rules/registry.json"
SETTINGS = "config/ai/claude/settings.json"
PRE_BASH = "config/ai/claude/hooks/pre-bash.sh"
HOOK_DIR = "config/ai/claude/hooks"
# stop-gate.py 是 Stop 類 hook 的 dispatcher，它列出的子檢查也算被引用（dispatcher 自己仍須在 settings.json 註冊）
REFERENCERS = [SETTINGS, PRE_BASH, "script/git-hooks/pre-commit", "config/ai/claude/hooks/stop-gate.py"]
LAYERS = ("structure", "block", "test", "judgment", "reminder")
SELF_SKIP = ("script/common/rules_audit.py", "docs/specs/rule-enforcement/")
SKIP_DIRS = {".git", "node_modules", "__pycache__", ".ai", ".venv"}
BULLET = re.compile(r"^\s*- ")
HOOK_PATH = re.compile(r"hooks/([A-Za-z0-9_.-]+\.(?:sh|py))")
SOURCED = re.compile(r'^\s*\.\s+"\$D/([A-Za-z0-9_.-]+\.sh)"', re.M)
EXC = re.compile(r"rule-exception:\s*(\S+)(.*)")
EXC_KEY = re.compile(r"\b(reason|expires|approver)=")


def sha(text):
    norm = " ".join(text.split())
    return hashlib.sha256(norm.encode("utf-8")).hexdigest()[:12]


def parse_bullets(text):
    """回傳 bullet 文字清單（去掉 '- '，續行以空白接起）。code fence 內不算。"""
    out, cur, fence = [], None, False
    for line in text.splitlines():
        if line.lstrip().startswith("```"):
            fence = not fence
            if cur is not None:
                out.append(cur)
                cur = None
            continue
        if fence:
            continue
        if BULLET.match(line):
            if cur is not None:
                out.append(cur)
            cur = BULLET.sub("", line, count=1)
        elif cur is not None and line.strip() and not line.lstrip().startswith(("#", ">")):
            cur += " " + line.strip()
        else:
            if cur is not None:
                out.append(cur)
            cur = None
    if cur is not None:
        out.append(cur)
    return out


class Worktree:
    def __init__(self, root):
        self.root = root

    def read(self, rel):
        try:
            with open(os.path.join(self.root, rel), encoding="utf-8") as f:
                return f.read()
        except OSError:
            return None

    def isfile(self, rel):
        return os.path.isfile(os.path.join(self.root, rel))

    def exception_candidates(self):
        return list_files(self.root)


class Index:
    """從 git index（或 rev 指定的 commit tree）讀內容；檔案不在其中就當不存在。"""

    def __init__(self, root, rev=None):
        self.root = root
        if rev:
            r = subprocess.run(["git", "-C", root, "rev-parse", "--verify", "--quiet", rev + "^{commit}"],
                               capture_output=True, check=True)
            rev = r.stdout.decode().strip()
            cmd = ["git", "-C", root, "ls-tree", "-r", "-z", "--name-only", rev]
        else:
            cmd = ["git", "-C", root, "ls-files", "-z"]
        self.rev = rev
        r = subprocess.run(cmd, capture_output=True, check=True)
        self.files = {p for p in r.stdout.decode("utf-8", "replace").split("\0") if p}

    def read(self, rel):
        if rel not in self.files:
            return None
        r = subprocess.run(["git", "-C", self.root, "show", (self.rev or "") + ":" + rel], capture_output=True)
        return r.stdout.decode("utf-8", "replace") if r.returncode == 0 else None

    def isfile(self, rel):
        return rel in self.files

    def exception_candidates(self):
        if self.rev:
            cmd = ["git", "-C", self.root, "grep", "-z", "-l", "-I", "-F", "rule-exception:", self.rev]
        else:
            cmd = ["git", "-C", self.root, "grep", "--cached", "-z", "-l", "-I", "-F", "rule-exception:"]
        r = subprocess.run(cmd, capture_output=True)
        pre = self.rev + ":" if self.rev else ""
        return sorted(p[len(pre):] for p in r.stdout.decode("utf-8", "replace").split("\0") if p)


def list_files(root):
    if os.path.isdir(os.path.join(root, ".git")):
        try:
            r = subprocess.run(["git", "-C", root, "ls-files", "-z", "-co", "--exclude-standard"],
                               capture_output=True, check=True)
            return [p for p in r.stdout.decode("utf-8", "replace").split("\0") if p]
        except (OSError, subprocess.CalledProcessError):
            pass
    files = []
    for d, dirs, names in os.walk(root):
        dirs[:] = [x for x in dirs if x not in SKIP_DIRS]
        files += [os.path.relpath(os.path.join(d, n), root) for n in names]
    return files


def settings_hook_basenames(settings_text):
    names = set()
    try:
        data = json.loads(settings_text)
    except ValueError:
        return None

    def walk(o):
        if isinstance(o, dict):
            c = o.get("command")
            if isinstance(c, str):
                names.update(HOOK_PATH.findall(c))
            for v in o.values():
                walk(v)
        elif isinstance(o, list):
            for v in o:
                walk(v)
    walk(data.get("hooks", {}))
    return names


def audit(root, today, staged=False, rev=None):
    errs = []
    staged = staged or bool(rev)
    src = Index(root, rev) if staged else Worktree(root)
    read = src.read
    reg_text = read(REGISTRY)
    if reg_text is None:
        return [f"找不到 {REGISTRY}。修法：建立 registry（欄位見 docs/specs/rule-enforcement/SPEC.md）。"]
    try:
        reg = json.loads(reg_text)
    except ValueError as e:
        return [f"{REGISTRY} 不是合法 JSON（{e}）。修法：修正語法後重跑。"]
    rules, hooks = reg.get("rules", []), reg.get("hooks", [])

    ids = set()
    for e in rules + hooks:
        i = e.get("id")
        if not i or i in ids:
            errs.append(f"registry id 缺漏或重複：{i!r}。修法：每筆 id 必須唯一（規則 AG-001 / hook HK-001 格式）。")
        ids.add(i)
        if e.get("layer") not in LAYERS:
            errs.append(f"{i} 的 layer={e.get('layer')!r} 不合法。修法：改成 {'/'.join(LAYERS)} 其中之一。")

    # 1. bullet <-> registry
    resident_bytes = 0
    for rel in RESIDENT:
        text = read(rel)
        if text is None:
            errs.append(f"找不到常駐文字 {rel}。修法：還原檔案，或同步更新 rules_audit.py 的 RESIDENT 清單。")
            continue
        resident_bytes += len(text.encode("utf-8"))
        have = {}
        for b in parse_bullets(text):
            have.setdefault(sha(b), b)
        want = {}
        for r in rules:
            if r.get("file") == rel:
                want.setdefault(r.get("text_sha"), r)
        for h, b in have.items():
            if h not in want:
                errs.append(f"{rel} 有未登記的 bullet「{b[:40]}…」(text_sha={h})。"
                            f"修法：在 {REGISTRY} 的 rules 新增一筆 file={rel}、text_sha={h}，"
                            "並填 layer / enforcer / test / origin；沒有執行者就標 judgment。")
        for h, r in want.items():
            if h not in have:
                errs.append(f"registry {r.get('id')} 的 text_sha={h} 在 {rel} 找不到對應 bullet（文字被改或刪）。"
                            f"修法：把 {r.get('id')} 的 text_sha 更新成新文字的雜湊，或刪除該筆。")

    # 5. 預算
    budget = reg.get("text_budget_bytes")
    if not isinstance(budget, int):
        errs.append(f"{REGISTRY} 缺 text_budget_bytes（整數）。修法：填入目前 5 份常駐文字的總位元組數。")
    elif resident_bytes > budget:
        errs.append(f"常駐文字共 {resident_bytes} bytes，超出預算 {budget}（多 {resident_bytes - budget}）。"
                    "修法：刪減或搬到 skill / 專案文件；預算只降不升，不要調高 text_budget_bytes。")

    # 2. block/test 的 enforcer、引用、test
    refs = "\n".join(read(p) or "" for p in REFERENCERS)
    for e in rules + hooks:
        if e.get("layer") not in ("block", "test"):
            continue
        i, enf, tst = e.get("id"), e.get("enforcer") or e.get("path"), e.get("test")
        if not enf:
            errs.append(f"{i} layer={e['layer']} 但沒有 enforcer。修法：填 enforcer 檔案路徑，或把 layer 改成 judgment / reminder。")
        elif not src.isfile(enf):
            errs.append(f"{i} 的 enforcer {enf} 不存在。修法：還原檔案，或把 layer 降級為 judgment / reminder。")
        elif os.path.basename(enf) not in refs:
            errs.append(f"{i} 的 enforcer {enf} 沒被 settings.json、pre-bash.sh 或 pre-commit 引用（等於沒啟用）。"
                        "修法：在 settings.json 註冊，或在 pre-bash.sh source，或把 layer 降級。")
        if not tst:
            errs.append(f"{i} layer={e['layer']} 但沒有 test。修法：補一份會讓空殼變紅的測試並填 test 路徑，或把 layer 降級。")
        elif not src.isfile(tst):
            errs.append(f"{i} 的 test {tst} 不存在。修法：補上測試檔，或更正 test 路徑。")

    # 3. settings.json 的 hook 都在 registry
    st = read(SETTINGS)
    if st is not None:
        names = settings_hook_basenames(st)
        if names is None:
            errs.append(f"{SETTINGS} 不是合法 JSON，無法稽核 hook。修法：先修正 JSON。")
            names = set()
        pb = read(PRE_BASH) or ""
        names |= set(SOURCED.findall(pb))
        registered = {os.path.basename(h.get("path", "")) for h in hooks}
        for n in sorted(names - registered):
            errs.append(f"hook {n} 已註冊在 settings.json / pre-bash.sh 但不在 registry。"
                        f"修法：在 {REGISTRY} 的 hooks 新增 path={HOOK_DIR}/{n}、layer、test（block 類必須有測試）。")

    # 4. 行內破例
    for rel in src.exception_candidates():
        if rel.startswith(SELF_SKIP):
            continue
        if staged:
            body = src.read(rel)
        else:
            p = os.path.join(root, rel)
            try:
                if os.path.getsize(p) > 2_000_000 or not os.path.isfile(p):
                    continue
                with open(p, encoding="utf-8", errors="ignore") as f:
                    body = f.read()
            except OSError:
                continue
        if not body or "rule-exception:" not in body:
            continue
        for n, line in enumerate(body.splitlines(), 1):
            m = EXC.search(line)
            if not m or m.group(1).startswith("<"):
                continue
            where, rid, rest = f"{rel}:{n}", m.group(1), m.group(2)
            pos = [(k.start(), k.group(1), k.end()) for k in EXC_KEY.finditer(rest)]
            kv = {}
            for j, (_, key, end) in enumerate(pos):
                stop = pos[j + 1][0] if j + 1 < len(pos) else len(rest)
                kv[key] = rest[end:stop].strip().rstrip("-*/> ").strip()
            for key in ("reason", "expires", "approver"):
                if not kv.get(key):
                    errs.append(f"{where} 的 rule-exception 缺 {key}。"
                                "修法：寫成 rule-exception: <id> reason=<原因> expires=<YYYY-MM-DD> approver=<核准人>。")
            if rid not in ids:
                errs.append(f"{where} 的 rule-exception 指向不存在的 id {rid}。修法：改成 registry 內的規則 id，或移除破例。")
            if kv.get("expires"):
                try:
                    if datetime.date.fromisoformat(kv["expires"]) < today:
                        errs.append(f"{where} 的 rule-exception 已於 {kv['expires']} 過期。"
                                    "修法：移除破例並遵守規則；仍需要就重新取得核准並更新 expires。")
                except ValueError:
                    errs.append(f"{where} 的 expires={kv['expires']} 不是 YYYY-MM-DD。修法：改成合法日期。")
    return errs


def main():
    # Windows 管線預設用 ANSI code page（如 cp950），git hook 擷取的訊息會變亂碼；固定輸出 UTF-8
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8")
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", default=os.path.abspath(os.path.join(here, "..", "..")))
    ap.add_argument("--staged", action="store_true", help="全部從 git index 讀，不看工作區")
    ap.add_argument("--rev", help="全部從該 commit 的 tree 讀（pre-push 稽核被推送的 tip；語意同 --staged）")
    ap.add_argument("--today", help="測試用：覆寫今天日期 YYYY-MM-DD")
    a = ap.parse_args()
    today = datetime.date.fromisoformat(a.today) if a.today else datetime.date.today()
    try:
        errs = audit(a.root, today, a.staged, a.rev)
    except subprocess.CalledProcessError:
        print(f"[rules-audit] 無法讀取 {a.rev or 'index'}（不是有效的 commit？）。", file=sys.stderr)
        return 2
    for e in errs:
        print(f"[rules-audit] {e}", file=sys.stderr)
    if errs:
        print(f"[rules-audit] 共 {len(errs)} 項違規。", file=sys.stderr)
        return 1
    print("[rules-audit] OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
