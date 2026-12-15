---
id: spec-codex-agy-routing
title: codex 與 agy 融入派工
status: draft
created: 2026-12-15
updated: 2026-12-15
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
