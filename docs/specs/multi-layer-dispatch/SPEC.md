---
id: spec-multi-layer-dispatch
title: shoal 多層派工（深度三層）
status: draft
created: 2026-12-15
updated: 2026-12-15
author: Miyago
tags: [shoal, agents]
priority: high
---

# shoal 多層派工（深度三層）

## Background

2026-12-15 Miyago 決定取消 shoal「child 不派 child」的深度 1 限制，開到三層，追求派工效益。

已查證的事實：

- Claude Code 預設允許 subagent 再派，最多三層（`CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH`）；到上限時該層的 `Agent` 工具會被拿掉。agent 定義的 `tools` 要含 `Agent`。來源：code.claude.com/docs/en/sub-agents.md。
- hook payload 有 `agent_id`、`agent_type`；subagent 內的 PreToolUse 帶的是呼叫者自己的 `agent_id`（`bash-write-tracker.py:134` 已這樣用）。文件沒有 parent 欄位。
- shoal 的限制只在文字：9 個 role 檔寫「Never spawn further subagents」，工具清單沒列 `Agent`；registry 有 CL-011。
- `settings.json` 目前只註冊 SubagentStop，沒有 SubagentStart。
- `completion-evidence-guard.py:128` 跳過 sidechain，main 看不到 child 內部的驗證。

依賴：`hook-strict-evolution` 的 Phase B（Stop dispatcher）。

## Requirements (EARS)

- **R1**: Dispatch matrix, enforced by a PreToolUse(Agent) guard that reads the caller's `agent_type`:
  - main：任何 role。
  - `executor` → `executor`、`applier`、`scout`、`watcher`、`verifier`、`neon`、`codex`。
  - `researcher` → `researcher`、`scout`、`neon`。
  - `verifier` → `scout`、`watcher`。
  - 其他 role（`scout`、`applier`、`watcher`、`plan-critic`、`security-reviewer`、`security-executor`、`neon`、`codex`）不得派工。
  `security-*` 只能由 main 派。
  測試：executor 派 executor 放行；verifier 派 executor 擋；scout 派任何 role 擋。
- **R2**: `settings.json` shall set `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=3` explicitly, so main → executor → executor → leaf is reachable and a fourth level is not.
- **R3**: The guard shall record each dispatch as `{caller agent_id or "main", tool_use_id, subagent_type, t}` in `~/.claude/state/dispatch/<session>.json`. SubagentStart shall pair the new `agent_id` with the oldest unpaired record of the same `subagent_type`; SubagentStop shall remove it. Records older than 30 minutes are dropped.
- **R4**: While a caller has 3 live children, its next Agent call shall be denied; while the session has 8 live agents, any Agent call shall be denied.
  測試：3 個並行後第 4 個擋；其中一個 Stop 後放行；TTL 過期後放行；pairing 失敗時只算 session 總量。
- **R5**: When a child stops, SubagentStop shall copy its verification events (successful VERIFY_CMD runs and their trees) and its writes into the session's state, so the main completion-evidence check counts a verifier run inside an executor.
  測試：executor 內部派 verifier 驗證後，main 收尾放行；executor 內部改檔未驗證時 main 收尾被擋。
- **R6**: The 「Never spawn further subagents」 text in the 9 role files and the bootstrap, and registry rule CL-011, shall be replaced by the R1 matrix; roles allowed to dispatch get `Agent` in `tools`.
- **R7**: Each role brief template shall state the caller's remaining depth, so a depth-2 executor knows its children cannot dispatch.

## Non-goals

- 不用 agent teams（官方明寫不支援巢狀）。
- 不做跨 session 的額度帳本；只做並行上限。

## Alternatives Considered

### 只給 executor 派工、深度 2

實作較簡單，但 Miyago 指定三層；executor 派 executor 處理子模組是三層的主要用途。

### 靠 `tools: Agent(scout, ...)` 限制可派 role

文件沒查到這種語法，未驗證前不依賴；先用 PreToolUse guard，查到再簡化。

## Rabbit Holes

- SubagentStart 配對在同型並行時可能配錯；錯配只影響 per-caller 計數，session 總量仍正確。
- 三層並行時額度消耗會放大；上線後一週比較 Claude 額度用量，超過原本 1.5 倍就把 session 上限降到 5。

## Phases

1. shoal 改 role 檔、bootstrap、matrix guard（shoal repo 開 PR）。
2. dotfile 加 SubagentStart、state、R5 的驗證歸屬。
3. 用一個真實多模組任務試跑，量並行數與額度。
