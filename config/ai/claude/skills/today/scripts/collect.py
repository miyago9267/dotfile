#!/usr/bin/env python3
"""收集最近 N 個工作天 Miyago 在 ITRD / DevOps 範圍的工作證據（read-only）。

來源：
  1. git commits（所有 branch，author 符合 AUTHOR_RE）
  2. Claude Code session（~/.claude/projects）：每個 session 檔各一組（首問、「結果：」回覆、末則回覆）
     另含 ITRD memory 新檔的 description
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


TZ = dt.timezone(dt.timedelta(hours=8))  # 台灣時間
MAX_TURNS = 6


def local_ts(raw: str):
    try:
        return dt.datetime.fromisoformat(raw.replace("Z", "+00:00")).astimezone(TZ)
    except ValueError:
        return None


def claude_sessions(since: dt.date, until: dt.date | None = None):
    """每個 session 檔每天一組：date -> [(start_time, label, sid8, range, [lines])]。"""
    out = defaultdict(list)
    base = HOME / ".claude/projects"
    if not base.exists():
        return out
    cutoff = dt.datetime.combine(since, dt.time()).timestamp()
    for proj in base.iterdir():
        if not proj.is_dir() or not SESSION_RE.search(proj.name):
            continue
        label = re.sub(r"^-(?:Users|home)-[^-]+-Project-", "", proj.name)
        for f in proj.glob("*.jsonl"):
            if f.stat().st_mtime < cutoff:
                continue
            per_day = defaultdict(lambda: {"first": None, "turns": [], "t0": None, "t1": None})
            cur = None  # 目前這一輪（提問在範圍內才有值）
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
                    t = local_ts(rec.get("timestamp", ""))
                    if t is None:
                        continue
                    text = " ".join(user_text(rec.get("message", {})).split())
                    if not text or text.startswith(SKILL_MARK):
                        continue
                    if is_user:
                        if len(text) < 6 or NOISE_RE.match(text) or "task-notification" in text:
                            continue
                        cur = None
                        if t.date() < since or (until and t.date() > until):
                            continue
                        slot = per_day[t.date().isoformat()]
                        slot["first"] = slot["first"] or text[:160]
                        cur = {"q": text[:80], "a": None}
                        slot["turns"].append(cur)
                        slot["t0"] = slot["t0"] or t
                        slot["t1"] = t
                    elif cur is not None:
                        cur["a"] = text[:160]
                        slot["t1"] = t
            for day, slot in per_day.items():
                if not slot["first"]:
                    continue
                lines = ["提問：" + slot["first"][:160]]
                lines += [f"{x['q']} → {x['a']}" for x in slot["turns"] if x["a"]][-MAX_TURNS:]
                rng = f"{slot['t0']:%H:%M}~{slot['t1']:%H:%M}"
                out[day].append((slot["t0"], label, f.stem[:8], rng, lines))
    return out


def memory_notes(since: dt.date, until: dt.date | None = None):
    """~/.claude/projects/*ITRD*/memory/*.md（MEMORY.md 除外）mtime 在範圍內者：date -> [line]。"""
    out = defaultdict(list)
    for f in (HOME / ".claude/projects").glob("*ITRD*/memory/*.md"):
        if f.name == "MEMORY.md":
            continue
        day = dt.datetime.fromtimestamp(f.stat().st_mtime, TZ).date()
        if day < since or (until and day > until):
            continue
        desc = ""
        text = f.read_text(encoding="utf-8", errors="ignore").splitlines()
        if text and text[0].strip() == "---":
            for ln in text[1:]:
                if ln.strip() == "---":
                    break
                if ln.startswith("description:"):
                    desc = ln.partition(":")[2].strip().strip("\"'")
                    break
        out[day.isoformat()].append(f"- {f.name}: {desc}")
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
    ap.add_argument("--day", help="只輸出這一天（YYYY-MM-DD），優先於 --days")
    ap.add_argument("--per-session", type=int, default=2, help="已不再使用，保留只為 CLI 相容")
    ap.add_argument("--no-sessions", action="store_true")
    ap.add_argument("--last-report", action="store_true", help="印出最近一則 Miyago 貼出的報告後結束")
    a = ap.parse_args()

    if a.last_report:
        last_report()
        return

    today = dt.date.today()
    if a.day:
        since = until = dt.date.fromisoformat(a.day)
        title = f"{since}（單日）"
    else:
        since, until = since_date(a.days, today), None
        title = f"{since} ~ {today}（{a.days} 個工作天）"
    commits = {d: v for d, v in git_commits(since).items() if not until or d <= until.isoformat()}
    sessions = {} if a.no_sessions else claude_sessions(since, until)
    journal = journal_items(since, until or today)
    memory = memory_notes(since, until)

    n_c = sum(len(v) for v in commits.values())
    n_j = sum(len(v) for v in journal.values())
    n_s = sum(len(v) for v in sessions.values())
    n_m = sum(len(v) for v in memory.values())
    print(f"counts: commits={n_c} journal={n_j} sessions={n_s} memory={n_m}")
    print(f"# Standup evidence  {title}\n")
    days = sorted(set(commits) | set(sessions) | set(journal) | set(memory), reverse=True)
    if not days:
        print("not enough data：這段期間沒有 commit、session、journal 或 memory 紀錄。")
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
            for _, proj, sid, rng, lines in sorted(sessions[day], key=lambda x: x[0]):
                print(f"- `{proj}` {rng} `{sid}`")
                for ln in lines:
                    print(f"  - {ln}")
        if memory.get(day):
            print("### memory")
            for item in sorted(memory[day]):
                print(item)
        if journal.get(day):
            print("### journal")
            for item in journal[day]:
                print(item)
        print()


if __name__ == "__main__":
    main()
