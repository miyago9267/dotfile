---
id: spec-codex-agy-routing
title: codex 與 agy 融入派工
status: draft
created: 2026-12-15
updated: 2026-12-16
author: Miyago
tags: [codex, agy, routing]
priority: medium
---

# codex 與 agy 融入派工

## Background

2026-12-15 Miyago 認為 Gemini 4 與 GPT-6.3-Astra 變強，想讓 agy 與 codex 參與實作與審查，不只當第二意見。

已查證的事實：

- codex-cli 0.169.0 模型清單第一位是 `gpt-6.3-astra`，推理檔位 low 到 ultra，`ultra` 會自動派工。
- 現行 `config/ai/claude/agents/codex.md`：model 為 haiku 的包裝 agent，原則是「不直接 apply diff」（:95）、codex 不得 commit 或 push（:28）。
- `neon` agent 用 agy plan mode 唯讀；agy subagent 的 model 只收 flash、pro、inherit、flash_lite。
- 2026-12-14 的審查實測（7 檔 558 行、6 個 bug）：Neon、Carbon、Hydrogen、Claude 經 agy 都滿分，題目沒有鑑別度。
- Claude 的 PreToolUse guard 只看得到外層 `codex exec`，看不到 codex 內部的 `rm`、讀 `.env`、git 操作；`completion-evidence-guard.py:24` 的 `WRITER_AGENTS` 不含 codex。

依賴：`multi-layer-dispatch`（executor 能派 codex、neon）。

## Requirements (EARS)

- **R1**: The `codex` agent shall call `codex exec -m gpt-6.3-astra` with reasoning `medium` by default and `high` when the brief says the task is hard.
- **R2**: For implementation, codex shall work in a fresh `git worktree` of the target repo under the scratch area, with `--sandbox workspace-write`, no network, and no commit or push. The agent returns the diff; a Claude role (`applier` or the calling `executor`) applies it in the real repo, so every Claude guard sees the edits.
- **R3**: A PreToolUse guard shall deny `codex exec` with `--dangerously-bypass-approvals-and-sandbox`, `--sandbox danger-full-access`, or a `--cd` outside a scratch worktree when the brief is implementation.
- **R4**: Before a diff from codex is applied, the applying role shall run the secret and `.ai/` checks on the diff (paths and added lines); a hit stops the apply.
- **R5**: Routing table in the shoal orchestration skill: bounded implementation with a clear done check → `codex`; read-only review, research and long-file summaries → `neon`; integration and judgment-heavy work → Claude `executor`.
- **R6**: Before R5 becomes the default, an A/B on 3 real backlog tasks shall compare Claude executor, codex and neon on pass rate (acceptance check passes without manual fix), wall time, and quota used. R5 only takes effect for a lane where the alternative is not worse on pass rate.

## Non-goals

- codex 直接改真實 repo（R2 用 worktree 加 patch 取代）。
- 改 agy subagent 只收四個別名的限制。

## Alternatives Considered

### codex 直接 workspace-write 真實 repo

省一次套用，但 Claude 的 secret、destructive、push 收據 guard 全部看不到 codex 內部動作，所以不選。

## Rabbit Holes

- 套用 patch 時與工作區的其他改動衝突；worktree 要從 HEAD 開，套用前先檢查目標檔沒有未提交改動。
- 審查題目要有鑑別度：A/B 用真實 backlog，不用人工植入的簡單 bug。

## Open Questions

- A/B 用哪 3 個任務？沒指定時，從 shoal 與 dotfile 近期 backlog 各挑一個實作、加一個審查。

## R2 實測

2026-12-16，codex-cli 0.169.0，scratch repo（scratchpad 下的假 repo，一個 `add` 函式加一個測試），任務：新增 `mul(a, b)` 與 `test_mul`。

流程：`git worktree add --detach` 開在 scratchpad → `command codex exec -m gpt-6.3-astra -c model_reasoning_effort="medium" --sandbox workspace-write -c sandbox_workspace_write.network_access=false --ignore-user-config --ephemeral --cd <worktree>` → `git diff` → `check-patch`（ok）→ 在假 repo `git apply --check` 與 `git apply` → `python3 test_calc.py` 2 項通過。

結論：

- 啟動橫幅顯示 `sandbox: workspace-write [workdir, /tmp, $TMPDIR]`、`reasoning effort: medium`、`approval: never`；任務內要求的 `curl -sI https://example.com` 失敗（exit 6，DNS 解析失敗），網路關閉生效。這個 sandbox 仍可寫 `/tmp` 與 `$TMPDIR`，所以 worktree 以外並非完全不可寫。
- codex 只改了指定的兩個檔；耗時約 45 秒、28,877 tokens。diff 乾淨套用，沒有 commit。
- 發現：這台 shell 有 `alias codex='codex --dangerously-bypass-approvals-and-sandbox'`（`config/zsh/alias.sh:27`），agent 的 Bash 也吃得到，裸的 `codex exec` 會讓 `--sandbox` 形同無效（第一次試跑的 `time` 輸出就帶出展開後的旗標）。因此 codex.md 一律寫 `command codex`，R3 的 guard 也擋裸的 `codex exec`。
- `git add -N .` 被 git-add-guard 擋，新增檔要逐檔 `git add -N <path>`；codex.md 已寫明。
- 未涵蓋：codex 內部寫 `.ai/` 或讀憑證路徑的行為（sandbox 讀取不受限），只靠 prompt 禁止加上 `check-patch` 事後檢查。

## R6 A/B 結果

2026-12-16。同一份中文 brief（含 done check）交給三條線，各在 scratchpad 下獨立 worktree 作業，互不看結果。Claude 線用 `shoal:executor`（T3 用 `shoal:verifier`）；codex 線用 `command codex exec -m gpt-6.3-astra`（實作 `medium` + `workspace-write` 無網路，T3 `high` + `read-only`）；neon 線用 `agent-call run --runtime agy --model gemini-4-neon-high`（唯讀，只跑 T3）。codex 與 neon 直接照 codex.md、neon.md 的旗標呼叫，沒有經過 haiku 包裝 agent，所以包裝層的 token 沒算。時間是牆鐘，用量是各自回報的 token（Claude 為 subagent_tokens，codex 為 `tokens used`，agy 為 `usage.total_tokens`）。

選題：T1 是 hook-strict-evolution 記為範圍外的 `find -delete`、`shred`、`git clean -fdx`；T2 是 `test_commit_attribution_guard.sh` 的 GAP「git 全域參數（-C）插在 commit 前面時 attribution 放行」（近期 SPEC 沒有明確 done check 的未完成項，這個 GAP 有現成測試、預估 2 個檔，且 dotfile 內可直接套用）；T3 審 4ea00f9。

### T1 destructive-guard 加 find -delete、shred、git clean -x（done check：test_destructive_guard.sh 全過且舊版跑新測試會紅）

| 線 | 通過 | 時間 | 用量 | 人工修正 | 備註 |
| --- | --- | --- | --- | --- | --- |
| Claude executor | brief 的 done check 過（311 案例，舊版 28 FAIL），但 run-all 不過 | 156 秒 | 92,221 tokens | 要：`rm_calls()` 輸出多了 `kind` 欄位，`test_shell_cmd.sh` 2 項 FAIL | diff +164/-27；brief 沒要求跑 test_shell_cmd |
| codex medium | 通過（300 案例，舊版 22 FAIL，test_shell_cmd 71 項全過） | 228 秒 | 53,492 tokens | 不用 | diff +196/-64，重構了 rm 的目標迴圈；採用並套用 |
| neon | 未跑（唯讀，不碰 repo） | - | - | - | - |

### T2 commit-attribution-guard 認得 git 全域參數（done check：test_commit_attribution_guard.sh 全過且舊版跑新測試會紅）

| 線 | 通過 | 時間 | 用量 | 人工修正 | 備註 |
| --- | --- | --- | --- | --- | --- |
| Claude executor | 通過（64 案例，舊版 9 FAIL） | 42 秒 | 53,180 tokens | 不用 | diff +21/-7，最小；採用並套用；引號內含空白的 `-C` 路徑不支援 |
| codex medium | 通過（67 案例，舊版 11 FAIL） | 51 秒 | 27,041 tokens | 不用 | diff +24/-9；支援引號內含空白的參數 |
| neon | 未跑 | - | - | - | - |

### T3 審查 4ea00f9（評分：我逐項重現或讀碼確認後的真陽性、誤報，與 7 個已確認問題族的召回）

已確認的 7 個問題族：V1 驗證過的 child 蓋掉 main 或其他 child 先前未驗證的改檔（`classify` 把摘要驗證設成全域 `last_verify`）；V2 省略 `subagent_type` 的派工紀錄永遠配不上 SubagentStart，卡 session 名額 30 分鐘；V3 被拒或失敗的 verifier、watcher 派工仍算驗證（`failed` 只擋 Bash）；V4 放行後被其他 guard 拒絕的派工留下孤兒紀錄，並劫持之後的配對；V5 背景啟動的驗證指令一啟動就算驗證；V6 `AGENT_ID.search` 取到回報文字裡引述的內層 agentId；V7 第二次 Stop 摘要失敗沿用舊的 `verified`，或 `tool_use_id` fallback 錯配。V1、V2、V3 的重現腳本在 scratchpad（`ab/t3-repro.py`），其餘讀碼確認並實跑。V5 與主流程既有語意一致，列為低。

| 線 | 通過（發現數 / 真陽性 / 誤報） | 召回 | 時間 | 用量 | 備註 |
| --- | --- | --- | --- | --- | --- |
| Claude verifier | 3 / 2 / 1 | 2/7（V2、V4） | 47 秒 | 48,074 tokens | 漏掉 V1、V3 兩個高嚴重度，還聲稱「誤放行方向沒找到問題」；誤報是 transcript 超過 10MB 的 fail-closed，SPEC 已記錄 |
| codex high | 7 / 6 / 1 | 5/7（V1、V3、V4、V5、V7） | 233 秒 | 88,060 tokens | 全部實跑；誤報是 Stop 被擋後提早釋放名額，SPEC 已記錄；漏 V2、V6 |
| neon high | 7 / 7 / 0 | 7/7 | 422 秒 | 177,705 tokens（含 1,031,563 cache read） | 全部實跑；最慢、用量最大 |

限制：召回的基準是三條線的聯集，三條線都漏掉的問題不在內；n 很小，只能當方向。

### 結論

- 實作線：codex 兩題都不經人工修正通過；Claude executor 兩題都過 brief 的 done check，但 T1 讓鄰近的 `test_shell_cmd.sh` 轉紅，需要人工修正。codex 的通過率不比 Claude 差，R5 的 codex 路由轉為正式；代價是 T1 的 diff 較大、牆鐘較慢。
- 審查線：這題的鑑別度夠（Claude 召回 2/7，neon 7/7、零誤報）。neon 不比 Claude 差，R5 的 neon 路由轉為正式；它最慢、用量最大，只適合不趕時間的唯讀審查。codex high 居中，適合要重現、要快一點的審查。
- 處置：shoal 路由表的「試行」字樣改為正式，並保留 fallback（lane 失敗或 `*_UNAVAILABLE`、`NEON_FAILED` 時改派 Claude role）。V1、V2、V3、V6、V7（第二次 Stop 摘要失敗）已修並附測試；V4、V5、V7 的 `tool_use_id` fallback 錯配列為低嚴重度，未修。

### 2026-12-24 重測 T3

`shoal:verifier` 改為 Opus 5.6／high 後，用同一提交 4ea00f9 在獨立副本重測（brief 重寫，沒有提示缺陷類型）：7 個問題族全部命中，201 秒，86,617 tokens。另外報告一項基準外的問題：驗證失敗的 Bash 若同時改檔，該改檔不會被記錄。只跑一次，只能當方向。

處置：Claude 端的唯讀審查、研究與讀檔摘要改以 Claude role 優先，`neon` 改作跨模型第二意見；R5 的 `neon` 預設路由在 Claude adapter 被這項決定取代，codex 路由不變。
