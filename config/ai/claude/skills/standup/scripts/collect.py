#!/usr/bin/env python3
"""收集最近 N 個工作天 Miyago 在 ITRD / DevOps 範圍的工作證據（read-only）。

來源：
  1. git commits（所有 branch，author 符合 AUTHOR_RE）
  2. Claude Code session（~/.claude/projects）：每個 session 每天的提問與結果
  3. sre-knowledge-base 當日 journal 的標題與表格第一欄
--last-report：印出 Miyago 最近貼出的週報（1. Infra 開頭）後結束。
輸出：依日期分組的 Markdown。
"""
import argparse
import datetime as dt
import json
import os
import re
import subprocess
from collections import defaultdict
from pathlib import Path

HOME = Path.home()
GIT_ROOTS = [
    HOME / "Project/Active/ITRD",
    HOME / "Project/Active/DevOps",
    HOME / "Project/Active/vigil",
    HOME / "Project/Note/itrd-knowledge-base",
    HOME / "Project/Note/sre-knowledge-base",
]
JOURNAL_DIR = HOME / "Project/Note/sre-knowledge-base/wiki/journal"
AUTHOR_RE = r"miyago"
# Claude project 目錄名是 cwd 把 / 換成 -
SESSION_RE = re.compile(r"ITRD|DevOps|vigil|itrd-knowledge-base|sre-knowledge-base", re.I)
NOISE_RE = re.compile(r"^\s*(<|\[|/|Caveat:|This session is being continued)")
SKILL_MARK = "Base directory for this skill"
REPORT_RE = re.compile(r"(?m)^\s*1\.\s*Infra")
TABLE_SEP_RE = re.compile(r"^\|[\s|:\-]+\|?$")


def since_date(workdays: int, today: dt.date) -> dt.date:
    d, left = today, workdays
    while left > 0:
        d -= dt.timedelta(days=1)
        if d.weekday() < 5:
            left -= 1
    return d


def find_repos():
    seen = set()
    for root in GIT_ROOTS:
        if not root.exists():
            continue
        for dirpath, dirnames, _ in os.walk(root):
            depth = len(Path(dirpath).relative_to(root).parts)
            if ".git" in dirnames:
                real = os.path.realpath(dirpath)
                if real not in seen:
                    seen.add(real)
                    yield Path(dirpath)
            dirnames[:] = [
                n for n in dirnames
                if depth < 4 and not n.startswith(".") and n not in ("node_modules", "vendor")
            ]


def git_commits(since: dt.date):
    out = defaultdict(list)  # date -> [(repo, subject)]
    for repo in find_repos():
        try:
            log = subprocess.run(
                ["git", "-C", str(repo), "log", "--all", "--no-merges",
                 f"--since={since.isoformat()} 00:00", f"--author={AUTHOR_RE}",
                 "-i", "--format=%ad\t%s", "--date=short"],
                capture_output=True, text=True, timeout=20,
            ).stdout
        except subprocess.TimeoutExpired:
            continue
        name = str(repo.relative_to(HOME / "Project"))
        seen = set()
        for line in log.splitlines():
            day, _, subj = line.partition("\t")
            if (day, subj) in seen:
                continue
            seen.add((day, subj))
            out[day].append((name, subj))
    return out


def user_text(msg):
    c = msg.get("content")
    if isinstance(c, str):
        return c
    if isinstance(c, list):
        return " ".join(p.get("text", "") for p in c if isinstance(p, dict) and p.get("type") == "text")
    return ""


def claude_sessions(since: dt.date):
    out = defaultdict(list)  # date -> [(project, text)]
    base = HOME / ".claude/projects"
    if not base.exists():
        return out
    cutoff = dt.datetime.combine(since, dt.time()).timestamp()
    since_s = since.isoformat()
    for proj in base.iterdir():
        if not proj.is_dir() or not SESSION_RE.search(proj.name):
            continue
        label = re.sub(r"^-(?:Users|home)-[^-]+-Project-", "", proj.name)
        for f in proj.glob("*.jsonl"):
            if f.stat().st_mtime < cutoff:
                continue
            per_day = defaultdict(lambda: {"first": None, "last": None, "result": None})
            with f.open(errors="ignore") as fh:
                for line in fh:
                    is_user = '"type":"user"' in line
                    if not is_user and '"type":"assistant"' not in line:
                        continue
                    try:
                        rec = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    if rec.get("isSidechain") or rec.get("isMeta"):
                        continue
                    ts = rec.get("timestamp", "")[:10]
                    if not ts or ts < since_s:
                        continue
                    text = " ".join(user_text(rec.get("message", {})).split())
                    if not text or text.startswith(SKILL_MARK):
                        continue
                    if is_user:
                        if len(text) < 6 or NOISE_RE.match(text):
                            continue
                        slot = per_day[ts]
                        slot["first"] = slot["first"] or text[:160]
                        slot["last"] = text[:160]
                    else:
                        per_day[ts]["result"] = text[:240]
            for day, slot in per_day.items():
                if slot["first"]:
                    out[day].append((label, slot["first"]))
                if slot["last"] and slot["last"] != slot["first"]:
                    out[day].append((label, slot["last"]))
                if slot["result"]:
                    out[day].append((label, "結果：" + slot["result"]))
    return out


def journal_items(since: dt.date, today: dt.date):
    out = {}  # date -> [line]
    d = since
    while d <= today:
        f = JOURNAL_DIR / f"{d.isoformat()}.md"
        if f.is_file():
            items = []
            in_table = False
            for raw in f.read_text(encoding="utf-8", errors="ignore").splitlines():
                line = raw.strip()
                if line.startswith("## ") or line.startswith("### "):
                    items.append(line)
                    in_table = False
                elif line.startswith("|"):
                    if not in_table:
                        in_table = True  # 表頭，跳過
                    elif TABLE_SEP_RE.match(line):
                        continue
                    else:
                        cell = line.strip("|").split("|")[0].strip()
                        if cell:
                            items.append(f"- {cell}")
                else:
                    in_table = False
            if items:
                out[d.isoformat()] = items
        d += dt.timedelta(days=1)
    return out


def last_report():
    base = HOME / ".claude/projects"
    files = sorted(base.glob("*/*.jsonl"), key=lambda p: p.stat().st_mtime, reverse=True)[:80]
    best = None  # (timestamp, text)
    for f in files:
        with f.open(errors="ignore") as fh:
            for line in fh:
                if '"type":"user"' not in line:
                    continue
                try:
                    rec = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if rec.get("isMeta"):
                    continue
                ts = rec.get("timestamp", "")
                if not ts or (best and ts <= best[0]):
                    continue
                text = user_text(rec.get("message", {}))
                if REPORT_RE.search(text) and SKILL_MARK not in text:
                    best = (ts, text)
    if best is None:
        print("not enough data：找不到符合的報告。")
        return
    print(f"# last report  {best[0]}\n")
    print(best[1][:4000])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--days", type=int, default=3, help="回溯幾個工作天（預設 3）")
    ap.add_argument("--per-session", type=int, default=2, help="已不再使用，保留只為 CLI 相容")
    ap.add_argument("--no-sessions", action="store_true")
    ap.add_argument("--last-report", action="store_true", help="印出最近一則 Miyago 貼出的報告後結束")
    a = ap.parse_args()

    if a.last_report:
        last_report()
        return

    today = dt.date.today()
    since = since_date(a.days, today)
    commits = git_commits(since)
    sessions = {} if a.no_sessions else claude_sessions(since)
    journal = journal_items(since, today)

    print(f"# Standup evidence  {since} ~ {today}（{a.days} 個工作天）\n")
    days = sorted(set(commits) | set(sessions) | set(journal), reverse=True)
    if not days:
        print("not enough data：這段期間沒有 commit、session 或 journal 紀錄。")
        return
    for day in days:
        wd = "一二三四五六日"[dt.date.fromisoformat(day).weekday()]
        print(f"## {day}（{wd}）")
        if commits.get(day):
            print("### commits")
            for repo, subj in sorted(commits[day]):
                print(f"- `{repo}` {subj}")
        if sessions.get(day):
            print("### claude sessions")
            for proj, text in sorted(set(sessions[day])):
                print(f"- `{proj}` {text}")
        if journal.get(day):
            print("### journal")
            for item in journal[day]:
                print(item)
        print()


if __name__ == "__main__":
    main()
