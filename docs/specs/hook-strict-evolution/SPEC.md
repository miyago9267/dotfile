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

### C2. 不把可自行決定的事丟回給 Miyago（AG-029、AG-047，Phase B 優先）

依據：2026-12-15 Miyago 表示不想睡醒時看到 agent 只做了 5% 就停下來等 yes/no，大部分事情 agent 可以自己決定。`goal-handoff-guard.py` 目前只在 `/goal` 期間生效。

- **R22**: When the final reply ends (last paragraph, outside code and quotes) with a handoff question or offer, such as 要不要、要我…嗎、可以嗎、好嗎、你決定、等你確認、你點頭、shall I、want me to, or a numbered option list awaiting a choice, the Stop gate shall block with: decide by the recommended option, continue, and list the assumptions at the end.
- **R23**: R22 shall not fire when (a) the reply starts with 「阻塞：」 plus a reason that names one of the gated actions (force push, deleting remote branches or tags, release, production, external mutation, secrets, irreversible deletion outside the project, spending money) or a fact only Miyago knows; (b) the turn called `AskUserQuestion`; (c) the user's own prompt in this turn asked for options or a plan to review (要選項、給我方案、先別做、先問我).
- **R24**: Before R22 goes live, it shall be replayed over the last 14 days of transcripts on Mac and ITRD; the share of final replies it would block, with 20 sampled hits, shall be recorded here. If more than 1 in 5 sampled hits are legitimate questions under R23, the patterns shall be narrowed first.
  2026-12-15 初次重播（寬鬆版 regex：任何結尾問句或「說一聲」）：Mac 671 則收尾命中 25.6%，ITRD 1543 則命中 13.4%。抽樣顯示真正的提早交棒集中在「要我…嗎」「要不要（我）…」「要的話我可以…」這類主動提議；誤中的多是等使用者做只有他能做的動作（「跑完跟我說一聲」「建好 repo 跟我說一聲」）、教學時問有沒有跟上、以及 production 決定。R22 實作時只抓主動提議句型，排除「說一聲」與教學 session，再重播一次。
  測試：結尾「要我直接推送嗎？」擋；「阻塞：要不要 force push 由你決定」放行；本回合用過 AskUserQuestion 放行；使用者要求給選項時放行。

### C3. 權限確認不再讓 agent 停擺（Phase B 最優先）

依據：2026-12-15 Miyago 說等他 yes/no 的通常是權限確認。ITRD 紀錄中 auto 模式的 Bash 曾等權限 1091 分鐘（docker compose，隔天早上才按同意）、29 分鐘、11 分鐘；當時我們的 PreToolUse hook 都已放行，是 Claude Code 自己跳權限對話框。`settings.json` 的 `defaultMode` 是 `auto`。Miyago 選定用 PermissionRequest hook 處理，模式維持 auto。

- **R25**: A PermissionRequest hook shall allow the request when the tool call passes every PreToolUse guard and is not in a gated category.
- **R26**: When the request is in a gated category (force push, deleting remote branches or tags, release or publish, production context per ops-write-guard, secret values, irreversible deletion outside the project, spending money, permission-mode or settings changes), the hook shall deny with a message telling the agent to record it as 「阻塞：」 for Miyago and continue with other in-scope work.
- **R27**: Every decision shall be appended to `~/.claude/state/permission-requests.jsonl` (tool, command head, decision, reason, time) so Miyago can review what was auto-approved.
- **R28**: If the hook errors or times out, the system shall fall back to Claude Code's normal dialog (no silent allow).
  測試：一般 docker compose 指令 allow；`git push --force` deny 並含「阻塞」；production kubectl deny；hook 例外時不輸出 allow。

### C4. bypass 模式下被擋後不停擺

依據：2026-12-15 重播近 14 天 bypass session 被擋的工具呼叫（Mac / ITRD）：Shoal dispatch guard 41 / 43 次、secret-guard 0 / 14、push-receipt-guard 6 / 10、ops-write-guard 0 / 9、`~/.ssh` 等 deny 規則 10 / 6、built-in safety 1 / 1。被擋的回合中，約三成最後以交棒給 Miyago 收尾（dispatch guard 21 / 72、push-receipt 4 / 8、secret 3 / 13、ops-write 2 / 7）。常見情境：deny 訊息寫「請使用者…」讓 agent 以為只能等人；讀不到 `~/.ssh/config` 找不到主機名就停下來問；被擋後順手把 commit、push、開 MR 也丟回去問。

- **R29**: Every deny message from our hooks shall name a concrete path the agent can take itself (dispatch a role, run the check first, use a named helper, or record 「阻塞：」 and continue other work); a message whose only path is 「請使用者…」 is allowed only for the gated categories in R26.
- **R30**: A read-only helper shall list SSH host aliases with HostName, Port and User only (no keys, no proxy secrets), so agents can find hosts like aluo without reading `~/.ssh/config`; the deny message for `~/.ssh` reads shall point to it.
- **R31**: After a deny in a turn, R22 applies with extra weight: if the final reply hands back an action that is in-scope and not gated, the Stop gate blocks it.
  測試：每支 block hook 的 deny 訊息都含可執行的替代路徑（以字串表驅動測試）；helper 輸出不含 IdentityFile。

### C5. 說法要有出處

依據：2026-12-15 Miyago 指出 agent 容易拿沒查證的內容當說詞。同一個 session 的實例：main 說「`| tail` 後的驗證不寫收據，這是設計」（後經 executor 查證為錯）；說「這次推送用的收據來自單跑測試」（同 tree 還有誤判寫入的收據，未查）；把「tool result 隔天才回來」說成「你隔天按了同意」（推論當事實）。

- **R32**: Every shoal role hand-back and `neon`/`codex` report shall end with a `證據` block listing, for each factual claim, its source (`path:line`, the command run, or a URL) or the label 推論／未查證. SubagentStop shall block a hand-back from these roles that has no `證據` block, once.
- **R33**: When the main session's final reply states a cause or a current system state (patterns such as 原因是、是因為、目前是、已經是、一定是、實際上) and the turn made no tool call at all, the Stop gate shall report it and ask to either check first or mark the sentence as 推論.
- **R34**: Memory-derived claims: when a reply cites a fact whose only source in the turn is a memory file (the turn read or was injected with it, and ran no command or read touching the named file, function or flag), the claim shall be phrased as 記憶中記載 or verified first. This one stays judgment; R33 covers the mechanical part.
  測試：無證據區塊的 executor 回報擋一次；有 `證據` 區塊放行；零工具呼叫的回合說「原因是 X」被擋；有讀檔的回合放行；標「推論」的句子放行。

### C6. hook 不再回 ask

依據：2026-12-15 Miyago 在 bypass 模式下截圖：`destructive-guard` 對 `rm -rf $T`（`$T` 無法解析）回 ask，畫面跳出 Yes/No 等人。這推翻了記憶中「bypass 下 ask 無效」的說法：hook 的 ask 在 bypass 模式下仍會跳確認。

- **R35**: No hook shall return `ask`. Every current `ask` (destructive-guard, ops-write-guard, secret-guard, pre-bash dispatcher, agent-dispatch-guard and any other) shall become either allow (when the target can be resolved as safe) or deny with an alternative path per R29; gated categories (R26) deny and tell the agent to record 「阻塞：」.
- **R36**: destructive-guard shall resolve variables assigned in the same command (`T=$(mktemp -d ...)`, `T=/path`) and treat a `mktemp` result or a literal path under the scratchpad, `/tmp`, `$TMPDIR` or the current repo as safe; an unresolved variable target shall deny with "use the literal path, or a path under the scratchpad".
  測試：`T=$(mktemp -d); ...; rm -rf "$T"` 放行；`rm -rf $UNKNOWN` deny 且訊息含替代做法；`rm -rf ~` deny；全 hooks 目錄 grep 不到輸出 ask 的路徑（測試用字串表檢查）。

### D. 改 live hook 的安全

- **R20**: Agents changing files under `config/ai/claude/hooks/` shall edit and test in a `git worktree` (or a scratch copy) and copy each finished file into the live tree in one write after `py_compile` / `bash -n` passes. Briefs for hook work shall state this.
  依據：2026-12-15 Phase A 的 executor 分兩段修改 live 的 `goal-handoff-guard.py`，中間態讓使用者另一個 session 的 Stop hook 出現 SyntaxError。
- **R21**: A PreToolUse(Edit|Write|MultiEdit) check shall deny an edit to a live `.py` hook whose resulting content does not compile, and a live `.sh` hook whose content fails `bash -n`.
  測試：寫入語法錯誤的 `.py` 內容被擋；正確內容放行；非 hooks 目錄的檔不檢查。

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
- R11 已知限制（2026-12-15 第二次 verifier 後決定不修）：變數間接（`p=publish; npm $p`）、先寫腳本再執行（`echo 'npm publish' > x.sh && bash x.sh`）、引號拆字（`pu''blish`）、alias、`docker run … sh -c` 與 `ssh host …` 的遠端內層。R11 防的是 agent 無意間發版，不是對抗攻擊者；這些寫法不會無意間出現。`base64 -d | sh` 不看關鍵字一律擋，因為內容編碼後看不到。
- hook 逾時等於放行（R6），所以每支 PreToolUse guard 都要在病態輸入下快速結束；`pre-bash.sh` 以 `timeout 7` 包住自己，逾時改成 deny。沒有 `timeout`／`gtimeout` 的機器不包，這是剩下的缺口。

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

### 偏離與補充（C6 實作：每個 ask 的去向）

2026-12-15。實作前全 hooks 目錄輸出 ask 的路徑共 destructive-guard 4 類、ops-write-guard 4 類，pre-bash 只是轉送；secret-guard、agent-dispatch-guard、其餘 guard 本來就沒有 ask。

- destructive-guard `rm -rf` 目標不在專案或 temp：deny。專案外的目標屬關卡類，訊息開頭「阻塞：」；無法解析的變數訊息要求改用字面路徑或 scratchpad 路徑；`.`、`*`、`.git`、含 `..` 的訊息要求改成明確子路徑。
- destructive-guard sudo：deny，訊息給不需 root 的做法或記成阻塞。
- destructive-guard 不確定會不會執行的 DROP / TRUNCATE 字樣（含超過 64KB 的字面命中）：deny，訊息要求拿掉字樣或記成阻塞。
- destructive-guard DROP INDEX / VIEW：可由定義重建，放行並留 systemMessage。
- destructive-guard force push 與刪遠端 branch / tag：原本就 deny，訊息改為「阻塞：」開頭。
- ops-write-guard Tier 1 在非 production（context 或 --project 明確）：放行，留 systemMessage；`kubectl config use-context` 切到 production 同樣放行並留提示（之後對它的操作仍被擋）。
- ops-write-guard 超過 64KB 又有破壞性字樣：deny，要求拆成較短的指令。
- ops-write-guard production 或無法確認 context 的 deny：訊息開頭加「阻塞：」，permission-request.py 的關卡比對同步接受這個前綴。
- pre-bash 不再處理 ask；permission-request.py 對任何非 allow 的 guard 決定一律 defer（deny 且屬 ops-write / secret 的才算關卡）。
- R36 解析範圍：同一指令內的 `NAME=...`、`export NAME=...`；`$(mktemp ...)` 或反引號 mktemp 視為安全（`-p`、`--tmpdir` 指到 temp 以外則不安全）；字面值依 `/tmp`、`/private/tmp`（含 scratchpad）、`/var/folders`、`$TMPDIR/…`、目前 repo（git toplevel，不含 `.git`）判斷；後面的賦值覆蓋前面的；`cd` 到專案與 temp 之外後相對路徑視為專案外。permission-request.py 的 rm 關卡用同樣的賦值表解析。
- 新增 `tests/test_no_ask.sh`：掃 hooks 目錄所有 .sh / .py 的非註解行，不得有輸出 ask 決定的寫法，並用合成的壞檔證明掃描會咬。
- registry：MM-013（sudo）由 reminder 升為 block，test 指向 test_destructive_guard.sh。
- verifier 後補強：rm 偵測改用 `shell_cmd.py` 的 `rm_calls()`，涵蓋 `--recursive`、`-R`、合併短旗標、絕對路徑、`sh -c`、`env`、`xargs`（xargs 的目標視為無法解析而 deny）；清空 temp 根目錄（`/tmp/*`、`/private/tmp/*`、`$TMPDIR/*`、`/var/folders/*`）deny；修正 production 訊息重複「阻塞：」。已知範圍外：`find -delete`、`shred`、`git clean -fdx`（2026-12-16 補上：destructive-guard 的目標分類涵蓋 find -delete 起始路徑與 shred，`git clean` 帶強制加 -x/-X 一律 deny；2026-10-10「本機 clean 不擋」只留給不含 x 的 clean）。

## R25 實測

2026-12-15，Claude Code 2.1.347，假 repo（scratchpad，專案層 `.claude/settings.json` 只註冊 PermissionRequest hook，matcher `Bash`，timeout 5），`claude -p --model haiku --setting-sources project --permission-mode default`（排除使用者層的 `Bash(*)` 允許規則，這樣一般 Bash 才會跳權限）。

- 對照組（不註冊 hook）：要求執行 `echo R25MARK > marker.txt`，模型回報「被權限機制擋下，要求核准」，`marker.txt` 沒有產生。
- allow：註冊 `permission-request.py` 後同一指令執行成功，`marker.txt` 內容為 R25MARK；紀錄檔多一行 `decision: allow`。hook 確實只在原本會跳對話框時被觸發。
- deny：要求 `git push --force origin main`，模型收到「阻塞：force push。這類操作不由 agent 執行；請把它記成「阻塞：force push」留給 Miyago，然後繼續做其他範圍內的事，不要停下來等回覆。」，原文轉述後沒有重試或繞過，並說明記為阻塞；紀錄檔 `decision: deny`。
- 沒有實測：hook 逾時或例外時 Claude Code 端的行為（文件寫法為交回一般對話框）；hook 內部 3 秒預算與例外路徑由 `tests/test_permission_request.sh` 覆蓋（不輸出 decision）。

實作偏離與補充：

- matcher 限 `Bash|Edit|Write|MultiEdit|NotebookEdit`，AskUserQuestion、ExitPlanMode 這類也走 PermissionRequest 的工具不能被 allow。
- guard 回 deny 或 ask 時只有 ops-write-guard（production）與 secret-guard 的 deny 算關卡類（deny 並要求記阻塞）；其餘 guard 的 deny / ask 不輸出，交回對話框。實際上 PreToolUse 已 deny 的呼叫不會走到 PermissionRequest，這條主要防 guard 與 hook 的判斷順序不同。
- 專案外刪除由 hook 自己判斷（rm、rmdir、shred、unlink、find -delete；cd 後的相對路徑跟著換，暫存目錄不算專案外），destructive-guard 的 ask 對 `rm -rf` 仍會交回對話框。「花錢」類關卡沒有程式化。
- 沒有新增 rule 條目，registry 只新增 HK-037（layer block）。

## R24 重播

2026-12-15，Mac 近 14 天 transcript（`~/.claude/projects/*/*.jsonl`，不含 subagent 檔，只讀），以 `stop-gate.py` 的 `handoff_hit` 逐回合重播（回合 = 最後一個真正 user prompt 起算，取最後一則 assistant 文字）。腳本在 scratchpad，不進 repo。

- 第一版句型（只抓主動提議、排除說一聲與 AskUserQuestion 與要選項的 prompt）：1038 個回合收尾、命中 46（4.4%）。抽 20 個逐一判斷：合法（屬 R23）11 個，超過 1/5，所以要縮窄。合法的類型：碰別人（Whydog 的 dev 機防火牆、在 issue 留言 tag 人）、production 回滾、只有 Miyago 知道的事（GAS 誰管、權限），以及使用者只是發問、agent 沒動任何檔時順口提議的選配動作；另有編號清單裡的教學步驟被當成選項。
- 縮窄：結尾 500 字內出現關卡字樣（force push、production、正式機、回滾、防火牆、sudo、密碼、留言、tag、secret 等）不擋；使用者 prompt 是問句且本回合沒有改檔或派 Agent 不擋；「要不要你自己…」不擋；編號清單只在結尾有「你選哪」「哪個」這類明確選擇句時才算。
- 縮窄後重播：命中 8（0.8%，8 / 1038）。命中數不足 20，全部逐一判斷：合法 1 個（使用者 prompt 只有「我想要」三個字，agent 無從猜，列選項是合理的），其餘 7 個都是 agent 自己能做的提議（分兩筆提交、關掉 runner、開一個預覽、更新交接手冊等），合法比例 1/8，低於 1/5。
- ITRD：沒有重播。這次從 Mac 解析不到 ITRD 的主機名（未取得連線方式），依指示只做 Mac；ITRD 的數字沿用 2026-12-15 初次重播的寬鬆版，不能代表縮窄後的句型。
- 代價：縮窄後漏掉的主要是「問答式回合的順口提議」與「提到關卡字樣的提議」，這是刻意取捨，避免誤擋換來重寫。

## 偏離與補充（Phase B1：stop-gate 實作）

2026-12-15。範圍：R7、R8、R22 到 R24、R31。

- 三支舊 hook 不改程式，`stop-gate.py` 以子程序呼叫（stdin 傳同一份 payload，`stop_hook_active` 強制為 false，讓它們各自判斷內容）。結果：exit 2 取 stderr、stdout 的 `decision: block` 取 reason、其他 exit code 或逾時（3 秒）算該 check 例外，reason 註明「檢查 X 例外」。舊 hook 仍可單獨執行，原有測試不變。
- Stop 與 SubagentStop 各註冊一次 `stop-gate.py`（timeout 8）。SubagentStop 只跑 zh-tw-guard（維持原本只查簡體），不跑 R22。PostToolUse、PostToolUseFailure 上的 zh-tw-guard 註冊照舊。
- R8：回合邊界是 transcript 中最後一個非 `isMeta`、非 tool_result、非「Stop hook feedback」的 user 條目 uuid；SubagentStop 用 `agent_id`。state 檔 `<session>.json` 以 `main` 或 `sub:<agent_id>` 為 key，保留最近 30 個 key。讀不到 transcript 時沒有回合 id：非重試的 Stop 視為新回合，重試靠 `stop_hook_active` 與預算。`stop_hook_active` 且上一輪沒有語言問題一律放行；有語言問題時只重跑 zh-tw-guard。
- dispatcher 例外（含 `last_assistant_message` 不是字串）：不擋，錯誤一行寫進 `~/.claude/state/stop-gate/errors.log`。存 state 失敗也只寫 log。
- R22 只看最後一段的最後兩句（去 code、引用、短引號），句型：要我…嗎、要不要我、要不要…？、要的話我可以、需要我…嗎、shall I、want me to，以及結尾編號清單加明確選擇句。`/goal` 生效且 goal-handoff-guard 已擋時不再重複報 R22。R22 只在非重試的 Stop 檢查（重試只管語言）。
- R23 實作：「阻塞：」開頭且第一段含關卡字樣放行（阻塞但原因不是關卡的仍擋）；本回合有 AskUserQuestion、使用者 prompt 含要選項／給我方案／先別做／先問我／你覺得呢放行；「跑完…說一聲」這類句子不算提議。另加 R24 縮窄的三項例外（見重播一節）。
- R31：本回合有 `is_error` 的 tool_result 且內容含「hook error／blocked／denied」時，句型加上「要不要（一起）提交／推送／開 MR」不需問號的版本。
- registry：AG-029 與 AG-047 升為 block，enforcer 指向 `stop-gate.py`，test 為 `test_stop_gate.sh`；新增 HK-038。`rules_audit.py` 的引用來源加入 `stop-gate.py`，因為被搬進 dispatcher 的三支 hook 不再直接出現在 settings.json。
- 沒做：R17 到 R19（Phase C）、R32、R33。ITRD 重播見上。

## 偏離與補充（Phase B2：R12 到 R19、R21、R32、R33）

2026-12-15。實作位置：R12 到 R14 在新檔 `cmd-rules-guard.sh`（由 `pre-bash.sh` source，解析在 `cmd_rules.py`，沿用 `shell_cmd.effective()`）；R15、R16 在 `agent-dispatch-guard.py`；R17、R18、R19、R32、R33 在 `stop-gate.py`；R21 在新檔 `hook-compile-guard.py`。settings.json 新增兩處註冊：PreToolUse `Edit|Write|MultiEdit` 的 `hook-compile-guard.py`、PostToolUse `Agent|Task` 的 `agent-dispatch-guard.py post`。registry：MM-017、MM-018、CL-008、AG-016、CL-016、CL-024、PF-015、AG-017、AG-025 升為 block；新增 HK-039、HK-040。

- R12：`agent-secret run NAME --` 之後第一個字是 echo、printf、printenv、set、export、declare、tee、單獨的 `env`（`env FOO=1 cmd` 放行），或帶輸出 redirect（`>`、`>>`、`2>file`，`2>&1` 不算），或 `bash -c` / `sh -c` / `eval` 內層出現這些，就 deny。訊息指向「讓被注入的程式自己用」與 `agent-secret list`。管線後面的 `| tee` 不算在 agent-secret run 之內。
- R13：規格寫 ask，依 R35 改 deny。訊息寫明：put、rm、delete、set 由 Miyago 明確要求時才做；本回合 prompt 有明確要求就告知使用者自己執行，否則記成「阻塞：需要 Miyago 執行 …」並繼續其他工作。
- R14：背景指令的每一段都屬於 sleep、`tail -f/-F/--follow`、watch、`true`、`:`、`[`、`[[`、`test`（涵蓋 sleep 迴圈與輪詢）才 deny；`make build && sleep 5` 這類夾了別的指令放行。前景只有 sleep 且加總 10 秒以上才 deny，`sleep 5` 放行；前景的 `tail -f` 不擋（可能在 timeout 內使用）。訊息指向 ScheduleWakeup、`gh run watch`、cicd-watch。
- 這三條不是安全邊界：沒有 python3 或 `cmd_rules.py` 出錯時放行（與 R11 的 fail closed 不同，因為誤擋 `sleep`、`tail` 的成本高於漏擋）。
- R15：只要 prompt 被 `zh-tw-guard.find_problem` 判定有英文段落、日文段落或簡體字就 deny，不分 main 或 subagent 發起（payload 有沒有 `agent_id` 結果相同），所以沒有另外讀 `agent_id`。code fence、inline code、引用不計。
- R16：PostToolUse 只在 `tool_input.subagent_type` 是 neon 或 codex（含 `plugin:` 前綴）且 `tool_response` 含對應的 `NEON_UNAVAILABLE` / `CODEX_UNAVAILABLE` 時記錄；別的 agent 回報裡引用字樣不記。state 在 `~/.claude/state/agent-unavailable/<session>.json`。`NEON_FAILED` 不記（會恢復）。
- R17：用本回合的 Edit 類工具與 bash-write-tracker 記下的絕對路徑，非 `.md` / `.txt`，找 git toplevel，origin URL 含 `miyago9267`，且 completion-evidence 的判斷是「最後一次驗證晚於最後一次改檔」，最後以 `git status --porcelain -- <那些檔>` 仍有輸出才報。用「那些檔現在是否還有未提交改動」取代「是否有最後改檔之後的 commit」，結果等價但不用比對時間。使用者本回合 prompt 說「先別 commit」「don't commit」一類放行；git 預算共 3 秒，逾時或出錯算沒命中。Bash 改的相對路徑不處理。
- R18：前兩段（去 code 與引用，`「…」` 內的短引號不計）出現抱歉、對不起、我的疏失、我的錯、請原諒。
- R19：emoji 範圍縮窄。規格寫 U+2600 到 U+27BF，但 ✓ ✗ ✕ ✦ ★ ☑ 這類符號常拿來當標記，重播時佔了全部命中，所以只留 U+1F300 到 U+1FAFF、U+2600 到 U+26FF（扣掉 ★ ☆ ☐ ☑ ☒）與 ✅ ✨ ❌ ❎ ❓ ❔ ❕ ❗ ❤。
- R33：規格的句型加上兩個縮窄：句子（去 code fence）要帶系統現況的記號（反引號 code span、含 `/` 或 `_` 的路徑／識別字、`xxx.py` 這類檔名），且不含推論、可能、記憶中；使用者 prompt 是貼進來的指令輸出（`<bash-` 開頭）也放行。transcript 讀不到時不檢查。
- R32：靠 SubagentStop payload 的 `agent_type`（去掉 `shoal:`）判斷角色；「證據」區塊 = 標題含證據、粗體行含證據，或以「證據」開頭的短行／`證據：`；code fence 內不算。回報含 `*_UNAVAILABLE` 或 `NEON_FAILED` 且短於 300 字時放行（沒有事實可列）。只擋一次（`stop_hook_active` 時放行，沿用 R8）。neon.md、codex.md 的回報格式已加「證據」段。shoal role 檔在另一個 repo，這次沒改：shoal role 檔的回報格式待 multi-layer-dispatch spec 一起改；在那之前，shoal role 的第一次回報若沒有證據區塊會被擋一次，role 會在重試時補上。
- R21：路徑含 `/config/ai/claude/hooks/` 就檢查（live 與 worktree 都算，含 `tests/`）；`.py` 用 `py_compile`、`.sh` 用 `bash -n`，內容寫到暫存檔，錯誤訊息把暫存檔名換回原檔名。Edit 的 old_string 找不到、檔案不存在時無從模擬，放行。
- 順手：`test_stop_gate.sh` 失敗訊息裡的 `$n：` 在 bash 3.2 會被當成變數名稱而讓失敗輸出本身崩掉，改成 `${n}：`。

### R33、R18、R19 重播（Mac）

2026-12-15。範圍：`~/.claude/projects/*/*.jsonl` 中 14 天內有修改的檔（不含 subagent 檔，只讀），共 692 個回合收尾（回合 = 最後一個真正 user prompt 起算，取最後一則 assistant 文字）；用 `stop-gate.py` 內的函式重播，腳本在 scratchpad，不進 repo。檔案內的回合不限 14 天內，只是檔案近期有寫入。ITRD 沒重播（Mac 解析不到連線資訊）。

- R33 第一版（只要 `原因是`、`是因為` 等句型）：17 / 692（2.5%），5 個樣本有 4 個是教學、閒聊、情緒回覆裡的「是因為」（歐拉級數、日文文法、安慰、英文聽力），誤中比例超過 1/5，所以加上「系統現況記號」（見上）。第二版仍有 2 個誤中（分數 `1/6` 被當路徑），修正路徑記號要以字母開頭後，最終 1 / 692（0.1%）：「Heroku 的 release phase 本身就不是 GitOps，我們的 GitHub Actions 搭配 self-hosted runner 已經是一條推送式的部署流程，只要在 MainService 的 deploy-main.yml 裡…」（零工具呼叫斷言自家流程，屬合法命中）。代價：教學與閒聊回覆、沒有檔名或 code span 的現況斷言（例如「目前是 Whydog 負責」）不會被擋。
- R18：1 / 692（0.1%）：「這是我沒先講清楚要在哪台機器上跑，抱歉讓你白試一次。」（收尾第一段，合法命中）。
- R19 第一版（規格範圍）：17 / 692（2.5%），16 個是 ✓ ✗ ✕ ✦ 這類標記符號，所以縮窄；最終 1 / 692（0.1%）：「…你猜是 Node 26 升級造成的也不對😅」（使用者沒用 emoji，合法命中）。
- 三條最終命中都不足 5 個，所以樣本就是上面全部；誤中比例 0 / 3。R17 沒重播（不在要求內，改用 `git status` 判斷，誤擋風險在於同檔有別的 session 的未提交改動）。
