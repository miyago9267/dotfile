#!/usr/bin/env python3
"""Stop / SubagentStop 統一關卡：一支 dispatcher 跑所有會擋的收尾檢查，違規合併成一則 reason。

Stop 檢查：zh-tw-guard（語言）、completion-evidence-guard（改檔未驗證）、goal-handoff-guard（/goal 期間交棒）
以子程序呼叫，行為不變；再加 R22 的主動提議偵測（不把可自行決定的事丟回給 Miyago）。
SubagentStop 只跑 zh-tw-guard。

預算（R8）：每回合（最後一個真正的 user prompt 起算）最多擋 2 次，state 在 ~/.claude/state/stop-gate/<session>.json。
stop_hook_active 時只在上一輪 reason 含語言問題、這次仍有語言問題時再擋；其餘放行。
單一 check 例外或逾時算該 check 未通過並在 reason 註明；dispatcher 自己例外則放行（不卡死 session），
錯誤記一行到 ~/.claude/state/stop-gate/errors.log。

R22：最後一段（去掉 code、引用）結尾若是「要我…嗎」「要不要我…」「要的話我可以…」「需要我…嗎」「shall I」「want me to」
或列編號選項等人選，擋下並要求照推薦做法繼續、結尾列假設。
R23 排除：等使用者做只有他能做的事（跑完／建好…跟我說一聲）、本回合用過 AskUserQuestion、使用者本回合要選項或方案、
「阻塞：」開頭且原因屬 R26 關卡或只有 Miyago 知道的事實。
R31：本回合有 hook deny 的 tool_result 時，句型再加上「要不要一起提交／推送／開 MR」。
R17：改過非文件檔、驗證過、但目標檔仍有未提交改動，且 repo 的 origin 屬 miyago9267，報「已驗證但未提交」。
R18：回覆前兩段（去 code、引用）出現道歉用語就報。
R19：回覆有 emoji 而使用者本回合 prompt 沒有 emoji、也沒提 emoji／表情符號，就報。
R33：回覆斷言原因或現況（原因是、目前是…），本回合零工具呼叫，且該句沒有標推論，就報。
R32（SubagentStop）：shoal role、neon、codex 的最後回報沒有「證據」區塊，擋一次。
"""

from __future__ import annotations

import concurrent.futures
import importlib.util
import json
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
MAX_BLOCKS = 2
CHECK_TIMEOUT = 3
STATE_KEEP = 30

LANG = "language"
MAIN_CHECKS = [
    (LANG, "zh-tw-guard.py"),
    ("completion", "completion-evidence-guard.py"),
    ("goal", "goal-handoff-guard.py"),
]
SUB_CHECKS = [(LANG, "zh-tw-guard.py")]


def state_dir() -> str:
    return os.path.expanduser("~/.claude/state/stop-gate")


def log_error(msg: str) -> None:
    try:
        os.makedirs(state_dir(), exist_ok=True)
        with open(os.path.join(state_dir(), "errors.log"), "a", encoding="utf-8") as f:
            f.write(time.strftime("%Y-%m-%dT%H:%M:%S") + "\t" + msg.replace("\n", " ") + "\n")
    except Exception:
        pass


def load_module(filename: str):
    spec = importlib.util.spec_from_file_location(
        filename[:-3].replace("-", "_"), os.path.join(HERE, filename)
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def run_check(name: str, script: str, payload: dict) -> tuple[str, str, str] | None:
    """跑一支既有 hook 當子程序，回傳 (kind, script, reason)；通過回傳 None。"""
    try:
        p = subprocess.run(
            [sys.executable, os.path.join(HERE, script)],
            input=json.dumps(payload, ensure_ascii=False),
            capture_output=True,
            text=True,
            timeout=CHECK_TIMEOUT,
        )
    except Exception as e:
        return (
            name,
            script,
            f"檢查 {script} 例外（{type(e).__name__}），視為未通過；請確認本回合收尾沒有這類問題。",
        )
    if p.returncode == 2:
        return name, script, p.stderr.strip() or f"{script} 擋下收尾但沒有說明原因。"
    if p.returncode != 0:
        return (
            name,
            script,
            f"檢查 {script} 例外（exit {p.returncode}），視為未通過；請確認本回合收尾沒有這類問題。",
        )
    try:
        out = json.loads(p.stdout) if p.stdout.strip() else {}
    except ValueError:
        return None
    if isinstance(out, dict) and out.get("decision") == "block":
        return name, script, str(out.get("reason") or "").strip()
    return None


# ---- transcript 本回合 ----


def scan_turn(path: str, ce) -> tuple[str | None, str, list[dict]]:
    """回傳 (回合 id, 該回合的 user prompt 文字, 回合內的條目)；讀不到回傳 (None, "", [])。"""
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except (OSError, TypeError):
        return None, "", []
    entries: list[dict] = []
    for idx in range(len(lines) - 1, -1, -1):
        try:
            e = json.loads(lines[idx])
        except ValueError:
            continue
        if not isinstance(e, dict) or e.get("isSidechain"):
            continue
        if ce.real_user(e):
            c = (e.get("message") or {}).get("content")
            text = (
                c
                if isinstance(c, str)
                else "\n".join(
                    b.get("text", "")
                    for b in c
                    if isinstance(b, dict) and b.get("type") == "text"
                )
            )
            if not text.startswith("Stop hook feedback"):
                return str(e.get("uuid") or f"line{idx}"), text, entries
            continue
        entries.append(e)
    return "start", "", entries


def tool_uses(entries: list[dict]):
    for e in entries:
        c = (e.get("message") or {}).get("content")
        if e.get("type") == "assistant" and isinstance(c, list):
            for b in c:
                if isinstance(b, dict) and b.get("type") == "tool_use":
                    yield b


DENY_RESULT = re.compile(r"hook (?:error|blocked|denied)|被 hook 擋", re.I)


def has_deny(entries: list[dict]) -> bool:
    for e in entries:
        c = (e.get("message") or {}).get("content")
        if e.get("type") != "user" or not isinstance(c, list):
            continue
        for b in c:
            if (
                isinstance(b, dict)
                and b.get("type") == "tool_result"
                and b.get("is_error")
            ):
                t = b.get("content")
                if isinstance(t, list):
                    t = " ".join(x.get("text", "") for x in t if isinstance(x, dict))
                if DENY_RESULT.search(str(t)[:400]):
                    return True
    return False


# ---- R22 / R23 / R31 ----

_SENT_END = r"[^。！？!?\n]"
PROPOSE = re.compile(
    rf"要我{_SENT_END}{{0,40}}[嗎吗呢?？]|要不要我|要不要{_SENT_END}{{0,30}}[?？]|"
    rf"要的話[，,]?我(?:可以|就|來|再)|需要我{_SENT_END}{{0,30}}[嗎吗?？]|"
    r"\bshall i\b|\bwant me to\b",
    re.I,
)
DENY_PROPOSE = re.compile(
    r"要不要(?:我)?(?:一起|順便|再|也)?(?:提交|推送|commit|push|開\s*(?:MR|PR)|合併|merge)|"
    rf"(?:提交|推送|commit|push|開\s*(?:MR|PR)){_SENT_END}{{0,6}}(?:好嗎|可以嗎|行嗎|嗎)",
    re.I,
)
# 等使用者做只有他能做的事，不是提議
USER_ONLY = re.compile(
    r"(?:跑完|建好|弄好|裝好|做完|完成後|好了之後|登入後|貼上後|授權後|準備好)[^。！？\n]{0,20}(?:說一聲|告訴我|跟我說|通知我|回我)|說一聲"
)
LIST_ITEM = re.compile(r"^\s*(?:[1-9][.)、．]|[（(][1-9][)）]|[①-⑨]|[A-D][.)、])\s*\S")
CHOICE_CUE = re.compile(r"你(?:要|想|選|挑|決定)[^。\n]{0,6}(?:哪|怎麼|什麼)|哪(?:個|一個|種|條|案|項)|選哪|選一|挑一|你選哪|which|pick one|choose", re.I)
USER_SELF = re.compile(r"要不要(?:你)?自己|你要不要|要不要你")
GATED_CTX = re.compile(
    r"正式(?:機|站|庫|環境|版)|回滾|rollback|防火牆|sudo|\broot\b|密碼|password|留言|不可逆|\btag\b|--force|"
    r"刪(?:除)?(?:遠端|分支)|只有你|只有 ?Miyago",
    re.I,
)
WRITE_TOOLS = {"Edit", "Write", "MultiEdit", "NotebookEdit"}
QUESTION = re.compile(r"[?？]|怎麼|為什麼|如何|什麼|哪|嗎|呢")
OPTIONS_ASKED = re.compile(
    r"要選項|給(?:我)?選項|給(?:我)?方案|列(?:出)?(?:選項|方案)|有哪些方案|先別做|先不要做|先不要動|先問我|你覺得呢"
)
BLOCKED_HEAD = re.compile(r"\A\s*\**阻塞[:：][\s*]*\S[^\n]{5,}")
GATED = re.compile(
    r"force.?push|強制推送|強推|刪(?:除)?遠端|遠端分支|遠端 ?tag|release|發版|發布|production|正式環境|\bprod\b|"
    r"secret|密鑰|機密|憑證|token|金鑰|專案外|花錢|付費|費用|扣款|權限設定|permission|settings|"
    r"只有[^。\n]{0,6}(?:知道|能決定)|R26",
    re.I,
)


def tail_block(text: str, ce_zh) -> tuple[str, list[str]]:
    """回傳 (最後兩句, 結尾的選項清單行)；先去掉 code、引用與短引號。"""
    cleaned = ce_zh.clean(text).strip()
    paras = [p for p in re.split(r"\n\s*\n", cleaned) if p.strip()]
    if not paras:
        return "", []
    last = paras[-1]
    lines = [ln for ln in last.splitlines() if ln.strip()]
    items = [ln for ln in lines if LIST_ITEM.match(ln)]
    if len(items) >= 2:
        lead = [ln for ln in lines if not LIST_ITEM.match(ln)]
        if len(items) == len(lines) and len(paras) > 1:
            lead = [ln for ln in paras[-2].splitlines() if not LIST_ITEM.match(ln)]
        return "\n".join(lead), items
    sentences = [s for s in re.split(r"(?<=[。！？!?])|\n", last) if s.strip()]
    return "".join(sentences[-2:]), []


def handoff_hit(text: str, user_text: str, entries: list[dict], zh) -> str | None:
    """回傳命中的片段，沒有或屬於 R23 例外回傳 None。"""
    if OPTIONS_ASKED.search(user_text or ""):
        return None
    if any(b.get("name") == "AskUserQuestion" for b in tool_uses(entries)):
        return None
    if BLOCKED_HEAD.match(text) and GATED.search(text.strip().split("\n\n")[0]):
        return None
    if GATED.search(text[-500:]) or GATED_CTX.search(text[-500:]):
        return None
    if not user_text.startswith("<") and QUESTION.search(user_text) and not any(
        b.get("name") in WRITE_TOOLS or b.get("name") == "Agent" for b in tool_uses(entries)
    ):
        return None
    body, items = tail_block(text, zh)
    if not body and not items:
        return None
    pat = PROPOSE
    if has_deny(entries):
        pat = re.compile(PROPOSE.pattern + "|" + DENY_PROPOSE.pattern, re.I)
    for s in re.split(r"(?<=[。！？!?])|\n", body):
        m = pat.search(s)
        if m and not USER_ONLY.search(s) and not USER_SELF.search(s):
            return s.strip()[:40]
    if items and CHOICE_CUE.search(body):
        return items[0].strip()[:40]
    return None


# ---- R17 / R18 / R19 / R32 / R33 ----

APOLOGY = re.compile(r"抱歉|對不起|我的疏失|我的錯|請原諒")
# 規格寫 U+2600–27BF，但 ✓ ✗ ✦ ★ ☑ 這類符號常當標記用，不算 emoji；只留 pictograph 與 ✅ ❌ ✨ ❗ ❓ ❤
EMOJI = re.compile("[\U0001F300-\U0001FAFF\u2600-\u2604\u2607-\u260F\u2613-\u26FF\u2705\u2728\u274C\u274E\u2753-\u2755\u2757\u2764]")
EMOJI_ASKED = re.compile(r"emoji|表情符號", re.I)
ASSERT = re.compile(r"原因是|是因為|目前是|已經是|一定是|實際上")
# 只管系統現況：句子要有 code span、路徑或英文識別字；教學、閒聊、情緒回覆的「是因為」不算
SYSTEM_TOKEN = re.compile(r"`[^`\n]+`|[A-Za-z.~][\w.~-]*[/_][\w./~-]+|\b\w+\.(?:py|sh|md|json|ya?ml|toml|ts|js|go|conf)\b")
HEDGE = re.compile(r"推論|可能|記憶中")
NO_COMMIT = re.compile(r"先別提交|先不要提交|不要提交|別提交|不用提交|先別 ?commit|不要 ?commit|別 ?commit|don'?t commit", re.I)
EVIDENCE = re.compile(
    r"^[ \t]*#{1,6}[ \t]*[^\n]*證據|^[^\n]*\*\*[^*\n]*證據[^*\n]*\*\*|"
    r"^[ \t]*(?:[-*][ \t]+|\d+[.)][ \t]*)?證據(?:[^\n]{0,10}$|[:：])",
    re.M,
)
EVIDENCE_ROLES = {
    "scout", "applier", "executor", "verifier", "plan-critic", "researcher", "watcher",
    "security-reviewer", "security-executor", "neon", "codex",
}
UNAVAILABLE = re.compile(r"_UNAVAILABLE|NEON_FAILED")
DOC_SUFFIXES = (".md", ".txt")
GIT_BUDGET = 3.0


def apology_hit(text: str, zh) -> str | None:
    paras = [p for p in re.split(r"\n\s*\n", zh.clean(text)) if p.strip()][:2]
    m = APOLOGY.search("\n".join(paras))
    return m.group(0) if m else None


def emoji_hit(text: str, user_text: str, zh) -> str | None:
    m = EMOJI.search(zh.clean(text))
    if not m or EMOJI.search(user_text or "") or EMOJI_ASKED.search(user_text or ""):
        return None
    return m.group(0)


def assertion_hit(text: str, entries: list[dict], zh, user_text: str = "") -> str | None:
    """本回合零工具呼叫時，回傳第一句沒標推論的斷言句前 30 字；使用者貼了指令輸出的回合不算。"""
    if user_text.lstrip().startswith("<bash-") or any(True for _ in tool_uses(entries)):
        return None
    for sent in re.split(r"(?<=[。！？!?])|\n", re.sub(r"```.*?```", "", text, flags=re.S)):
        if ASSERT.search(zh.clean(sent)) and not HEDGE.search(sent) and SYSTEM_TOKEN.search(sent):
            return sent.strip()[:30]
    return None


def has_evidence(text: str) -> bool:
    return bool(EVIDENCE.search(re.sub(r"```.*?```", "", text, flags=re.S)))


def evidence_missing(payload: dict, text: str) -> bool:
    role = str(payload.get("agent_type") or "").strip().lower()
    role = role[6:] if role.startswith("shoal:") else role
    if role not in EVIDENCE_ROLES or not text.strip():
        return False
    if UNAVAILABLE.search(text) and len(text) < 300:
        return False
    return not has_evidence(text)


def _git(args: list[str], cwd: str, deadline: float) -> str | None:
    left = deadline - time.monotonic()
    if left <= 0:
        return None
    try:
        p = subprocess.run(["git", "-C", cwd, *args], capture_output=True, text=True, timeout=min(left, 1.5))
    except Exception:
        return None
    return p.stdout if p.returncode == 0 else None


def uncommitted_hit(text: str, user_text: str, entries: list[dict], ce, session: str) -> list[str] | None:
    """已驗證、改過非文件檔、且這些檔在 miyago9267 的 repo 仍有未提交改動時，回傳檔案清單。"""
    if ce.BLOCKED.match(text) or NO_COMMIT.search(user_text or ""):
        return None
    writes = ce.load_bash_writes(session)
    last_edit, last_verify, _targets, _ = ce.classify(entries[::-1], writes, failed=ce.failed_ids(entries))
    if last_edit < 0 or last_verify <= last_edit:
        return None
    paths: list[str] = []
    for b in tool_uses(entries[::-1]):
        inp = b.get("input") or {}
        if b.get("name") in ce.EDIT_TOOLS:
            paths.append(str(inp.get("file_path") or inp.get("notebook_path") or ""))
        elif b.get("id") in writes:
            paths.extend(writes[b["id"]])
    paths = [p for p in dict.fromkeys(paths) if p.startswith("/") and not p.lower().endswith(DOC_SUFFIXES)]
    deadline = time.monotonic() + GIT_BUDGET
    by_repo: dict[str, list[str]] = {}
    for p in paths:
        d = os.path.dirname(p)
        while d and not os.path.isdir(d) and d != "/":
            d = os.path.dirname(d)
        top = _git(["rev-parse", "--show-toplevel"], d, deadline)
        if top:
            by_repo.setdefault(top.strip(), []).append(p)
    dirty: list[str] = []
    for top, files in by_repo.items():
        url = _git(["remote", "get-url", "origin"], top, deadline)
        if not url or "miyago9267" not in url:
            continue
        st = _git(["status", "--porcelain", "--", *files], top, deadline)
        if st and st.strip():
            dirty.extend(os.path.basename(f) for f in files)
    return dirty or None


# ---- state ----


def load_state(path: str) -> dict:
    try:
        with open(path, encoding="utf-8") as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except Exception:
        return {}


def save_state(path: str, state: dict) -> None:
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        while len(state) > STATE_KEEP:
            state.pop(next(iter(state)))
        tmp = f"{path}.{os.getpid()}.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(state, f, ensure_ascii=False)
        os.replace(tmp, path)
    except Exception as e:
        log_error(f"save_state {type(e).__name__}: {e}")


def gate(payload: dict) -> str | None:
    sub = payload.get("hook_event_name") == "SubagentStop"
    active = bool(payload.get("stop_hook_active"))
    ce = load_module("completion-evidence-guard.py")
    zh = load_module("zh-tw-guard.py")
    text = payload.get("last_assistant_message") or ""
    if not isinstance(text, str):
        raise TypeError("last_assistant_message 不是字串")

    transcript = payload.get("transcript_path")
    session = (
        payload.get("session_id")
        or os.path.splitext(os.path.basename(transcript or ""))[0]
        or "unknown"
    )
    if sub:
        key = f"sub:{payload.get('agent_id') or 'x'}"
        turn_id, user_text, entries = str(payload.get("agent_id") or "sub"), "", []
    else:
        key = "main"
        turn_id, user_text, entries = scan_turn(transcript or "", ce)
    spath = os.path.join(state_dir(), f"{session}.json")
    state = load_state(spath)
    st = state.pop(key, None)
    if (
        not isinstance(st, dict)
        or (turn_id is None and not active)
        or (turn_id is not None and st.get("turn") != turn_id)
    ):
        st = {"turn": turn_id, "blocks": 0, "lang": False}
    state[key] = st

    if st.get("blocks", 0) >= MAX_BLOCKS or (active and not st.get("lang")):
        save_state(spath, state)
        return None

    checks = [
        c for c in (SUB_CHECKS if sub else MAIN_CHECKS) if not active or c[0] == LANG
    ]
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(checks)) as ex:
        results = list(
            ex.map(
                lambda c: run_check(c[0], c[1], {**payload, "stop_hook_active": False}),
                checks,
            )
        )
    found = [r for r in results if r]
    if sub and not active and evidence_missing(payload, text):
        found.append(
            (
                "evidence",
                "stop-gate",
                "回報沒有「證據」區塊。結尾補一段「證據」：每個事實列出處（path:line、跑過的指令或 URL），"
                "沒查證的標「推論」或「未查證」；補完直接再回報一次。",
            )
        )
    if not sub and not active:
        sess = str(session)
        if turn_id is not None:
            try:
                files = uncommitted_hit(text, user_text, entries, ce, sess)
            except Exception as e:
                log_error(f"R17 {type(e).__name__}: {e}")
                files = None
            if files:
                found.append(
                    (
                        "uncommitted",
                        "stop-gate",
                        f"已驗證但未提交：{'、'.join(files[:5])}。Miyago 自己的 repo 改完驗證過就直接提交並推送目前分支；"
                        "先用明確路徑 git add 再 commit，不要停在這裡等人。",
                    )
                )
            hit = emoji_hit(text, user_text, zh)
            if hit:
                found.append(
                    (
                        "emoji",
                        "stop-gate",
                        "回覆含 emoji，但使用者本回合沒有用也沒要求。拿掉 emoji，語氣靠文字表達。",
                    )
                )
            hit = assertion_hit(text, entries, zh, user_text)
            if hit:
                found.append(
                    (
                        "assert",
                        "stop-gate",
                        f"本回合沒有任何工具呼叫，卻斷言原因或現況（「{hit}」）。先用工具查證再說；"
                        "查不了就在該句標「推論」或「記憶中記載」。",
                    )
                )
        hit = apology_hit(text, zh)
        if hit:
            found.append(
                (
                    "apology",
                    "stop-gate",
                    f"前兩段出現道歉用語「{hit}」。出事直接講原因與解法，不道歉；檢討只寫進 agent 自己的紀錄。",
                )
            )
    if not sub and not active and not any(r[0] == "goal" for r in found):
        hit = handoff_hit(text, user_text, entries, zh)
        if hit:
            found.append(
                (
                    "handoff",
                    "stop-gate",
                    (
                        f"最後一段用提議句把可自行決定的事丟回給 Miyago（「{hit}」）。"
                        "照推薦做法直接繼續做，結尾列出你做的假設；真正只有 Miyago 能決定的事"
                        "（force push、刪遠端、release、production、secret、專案外刪除、花錢、權限設定，或只有他知道的事實）"
                        "改用「阻塞：<原因>」開頭，或呼叫 AskUserQuestion。"
                    ),
                )
            )
    if not found:
        save_state(spath, state)
        return None

    st["blocks"] = st.get("blocks", 0) + 1
    st["lang"] = any(r[0] == LANG for r in found)
    save_state(spath, state)
    if len(found) == 1:
        return found[0][2]
    return f"收尾前有 {len(found)} 項要一次處理完：\n" + "\n".join(
        f"{i}. {r[2]}" for i, r in enumerate(found, 1)
    )


def main() -> None:
    try:
        payload = json.load(sys.stdin)
        if not isinstance(payload, dict):
            return
    except Exception:
        return
    try:
        reason = gate(payload)
    except Exception as e:
        log_error(f"gate {type(e).__name__}: {e}")
        return
    if reason:
        print(json.dumps({"decision": "block", "reason": reason}, ensure_ascii=False))


if __name__ == "__main__":
    main()
