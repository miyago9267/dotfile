---
id: spec-hook-strict-evolution
title: Hook 嚴格化（出錯擋下與規則程式化）
status: draft
created: 2026-12-15
updated: 2026-12-15
author: Miyago
tags: [hooks, rules]
priority: high
---

# Hook 嚴格化（出錯擋下與規則程式化）

## Background

2026-12-15 Miyago 要求 hook「十倍嚴格」，選定兩個方向：把能程式化的 judgment 規則改成 hook 強制，以及 block hook 出錯時改成擋下。同一天決定的多層派工與 codex/agy 融入拆成另外兩份 spec：`multi-layer-dispatch`、`codex-agy-routing`。

已查證的事實：

- registry 152 條規則：block 9、reminder 7、judgment 136。
- Neon 盤點 136 條 judgment：可強制 11、部分可強制 36、不可強制 89。
- scout 盤點 block hook 的 fail-open，真正的漏洞見 R1 到 R4。
- Stop hook 在 `stop_hook_active` 時行為不一致：`zh-tw-guard.py` 只在上一筆 feedback 是自己時放行，`completion-evidence-guard.py:211` 與 `goal-handoff-guard.py:60` 一律放行（plan-critic 2026-12-15）。

## Requirements (EARS)

### A. 出錯改成擋下

- **R1**: If `jq` is missing when `pre-bash.sh` runs, then the system shall deny every Bash call with a message naming the missing tool.
  測試：PATH 拿掉 jq 時 deny；有 jq 時照常（負向）。
- **R2**: If `push-receipt-guard.py` raises inside a git repo (git timeout, unreadable receipt, bad payload), then the system shall deny the push; outside a git repo it shall allow.
  測試：假 git 逾時 deny；非 git 目錄放行。
- **R3**: If `completion-evidence-guard.py` or `goal-handoff-guard.py` cannot read the transcript, then the system shall block once saying the guard could not verify, subject to R8.
  測試：transcript 路徑不存在時擋一次，重試放行。
- **R4**: When `git commit -F <file>` or `--file` is used, `commit-attribution-guard.sh` shall scan the message file.
  測試：訊息檔含 attribution 時 deny；正常訊息檔放行。
- **R5**: The system shall keep these pass-throughs: non-git cwd, non-matching commands, missing `sips`, and replies starting with 「阻塞：」 followed by at least 6 characters of reason.
- **R6**: Before Phase B starts, the timeout behavior of one PreToolUse hook and one Stop hook shall be measured in a scratch repo and recorded in this spec. If a timeout lets the call through, every block hook shall finish its git work within half its timeout or deny.

### B. Stop 預算（所有 Stop 規則的前提）

- **R7**: All Stop and SubagentStop checks that can block shall run inside one dispatcher `stop-gate.py`, which calls each check, merges every violation into one reason, and blocks at most once.
- **R8**: While `stop_hook_active` is true, the dispatcher shall allow, except when the previous block's reason listed a language violation and the retried reply still has one (zh-tw keeps its current one-retry behavior). A per-turn counter in `~/.claude/state/stop-gate/<session>.json` caps blocks at 2 per turn.
  測試：一則同時違反 completion-evidence、zh-tw、R12 的回覆只擋 1 次，reason 含三項；重試後只剩語言問題時再擋 1 次；第三次放行。

### C. 第一批規則程式化

每條規則都有正向與負向測試，mutation gate 會變紅；registry 把 layer 改成 block，並填上 enforcer 與 test。

PreToolUse（先做，誤擋風險最低）：

- **R9 (CL-021)**: When `git add` or a commit would stage a path under `.ai/`, the system shall deny.
- **R10 (CL-010, CL-012)**: When an Agent call names a bare shoal role without `shoal:`, or sets `model` on a `shoal:*` role, the system shall deny.
- **R11 (AG-032)**: When a command runs `gh release create`, `npm|pnpm|bun|cargo publish`, `twine upload` or `git push --tags`, the system shall ask.
  實作偏離：改成 deny（見「R6 實測」之後的偏離記錄）。
- **R12 (MM-017)**: When `agent-secret run ... --` is followed by `echo`, `printf`, `env`, `printenv`, `set`, `export`, `declare`, `tee`, an output redirect, or `bash -c`/`sh -c`/`eval` whose string contains any of those, the system shall deny.
- **R13 (MM-018)**: When `agent-secret put|rm|delete|set` runs, the system shall ask.
- **R14 (CL-008)**: When a Bash call is backgrounded and consists only of `sleep`, `tail -f`, `watch` or a sleep loop, or is a foreground `sleep` of 10 seconds or more with nothing else, the system shall deny.
- **R15 (AG-016)**: When the main session dispatches an Agent whose prompt has an English prose paragraph or simplified Chinese (zh-tw-guard detector), the system shall deny.
- **R16 (CL-016)**: When `neon` or `codex` returned `*_UNAVAILABLE` earlier in the session, a new dispatch of the same agent shall be denied with the fallback role named.

Stop（R7、R8 落地後才做）：

- **R17 (CL-024)**: When the turn changed non-`.md/.txt` files in a repo whose origin owner is `miyago9267`, the changes passed verification, and those changes are not in any commit made after the last change, the dispatcher shall report "verified but not committed". It shall not fire for doc-only turns, other owners' repos, unverified changes (completion-evidence reports those first), or replies starting with 「阻塞：」.
- **R18 (PF-015)**: When the first two paragraphs of the final reply, outside code and quotes, contain 抱歉、對不起、我的疏失、我的錯 or 請原諒, the dispatcher shall report it. English words are not checked.
- **R19 (AG-017)**: When the final reply has emoji (U+1F300 to U+1FAFF, U+2600 to U+27BF) outside code, and the last real user prompt in the transcript has neither emoji nor the words emoji／表情符號, the dispatcher shall report it.

## Non-goals

- 89 條不可強制的規則與 36 條部分可強制中誤擋風險中、高的（PF-021、AG-047、AG-029、CL-001、AG-019、PF-012、MM-003 等）。
- 多層派工與 codex 寫入（另開 spec）。

## Alternatives Considered

### 每支 Stop hook 各自守 `stop_hook_active`

現況就是這樣，結果取決於哪支先擋，第一輪違規在重試時沒人再查，所以改成單一 dispatcher。

### 136 條一次全做

誤擋會讓每則回覆都可能重寫，代價比漏擋高，所以分批。

## Rabbit Holes

- dispatcher 合併後，任一 check 例外要算該 check 不通過（R3 精神），但不能讓整個 dispatcher 崩潰後放行。
- R17 判斷「repo 是自己的」靠 `git remote get-url origin`，fork 與 mirror 要測。

## Phases

1. A：R1 到 R6，加上 R9、R10、R11。
2. B：R7、R8 的 dispatcher，把既有三支 Stop hook 搬進去，行為不變。
3. C：R12 到 R19。

每個 phase 結束跑 run-all、rules_audit、mutation gate，推送並同步 Mac、ITRD、aluo。

## R6 實測

2026-12-15，Claude Code 2.1.347，假 repo（scratchpad，專案層 `.claude/settings.json`），`claude -p --permission-mode bypassPermissions --model haiku`，prompt 要求用 Bash 執行 `echo R6MARK > marker.txt`。

- PreToolUse(Bash)：註冊一支 `sleep 5` 後輸出 deny 的 hook，`timeout` 1。結果 `marker.txt` 照樣被寫出（內容 R6MARK），工具呼叫沒有被擋。**逾時放行。**
- Stop：註冊一支 `sleep 5` 後輸出 `{"decision":"block"}` 的 hook，`timeout` 1。結果 session 正常收尾，hook 只被啟動一次（log 一行），回覆「done」照常送出，沒有被擋後重跑。**逾時放行。**

結論：hook 逾時等同放行，所以 block hook 必須在 timeout 一半內自己結束，否則自己 deny。逐一檢查既有 block hook：

- `pre-bash.sh` 與各 guard、`zh-tw-guard.py`、`completion-evidence-guard.py`、`goal-handoff-guard.py`：沒有 git 或其他外部呼叫，只有本地字串與檔案處理，不需改。
- `push-receipt-guard.py`：timeout 10 秒，但原本每次 git 呼叫各給 5 秒，多次呼叫加總可超過。已改成所有 git 呼叫共用 4.5 秒總預算（`PUSH_GUARD_BUDGET` 可覆寫），用完走 R2 的 deny 路徑。

## 偏離與補充（Phase A 實作）

- R11 由 ask 改 deny：`bypassPermissions` 下 ask 會被略過（見 claude-hook-behavior 記憶，2.1.281 實測），ask 等於沒擋。訊息為「請使用者自己執行，或由使用者明確授權後再做」，沒有新增旗標。規則文字 AG-032 對應的行為因此是 deny。
- R5 的「阻塞：」放行加上至少 6 個字的原因，套用在 `completion-evidence-guard.py` 與 `goal-handoff-guard.py`；既有測試中 `**阻塞：** 缺憑證。` 原因只有 4 字，改成較長的原因。
- R3：stdin 本身壞掉（JSON 解析失敗）時無從知道是不是重試，維持放行，只有 transcript 缺失或解析出錯才擋一次。
- R4：訊息檔讀不到（不存在、`-F -`）時不判斷，因為同一個指令先寫檔再提交的內容已在整條指令掃描範圍內。
- R9 實作在 `git-add-guard.sh`，路徑參數指到 `.ai/` 才擋；commit 訊息裡提到 `.ai/` 不擋。
- R11 實作在新檔 `release-guard.sh`（由 `pre-bash.sh` source），先去掉 heredoc 與引號內文字再比對。
- R10 實作在新檔 `agent-dispatch-guard.py`，settings 以 `Agent|Task` matcher 註冊。

