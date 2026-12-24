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
- **R4**: While a caller has 6 live children, its next Agent call shall be denied; while the session has 16 live agents, any Agent call shall be denied.
  測試：6 個並行後第 7 個擋；session 滿 16 個後第 17 個擋；其中一個 Stop 後放行；TTL 過期後放行；pairing 失敗時只算 session 總量。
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
- 三層並行時額度消耗會放大；上線後一週比較 Claude 額度用量，超過原本 1.5 倍就把 session 上限降到 5。（2026-12-24 由 Miyago 決定取代：上限改為同一 caller 6 個、session 16 個，理由是額度用不完、速度與品質優先。）

## Phases

1. shoal 改 role 檔、bootstrap、matrix guard（shoal repo 開 PR）。
2. dotfile 加 SubagentStart、state、R5 的驗證歸屬。
3. 用一個真實多模組任務試跑，量並行數與額度。

## SubagentStart 實測

2026-12-15，Claude Code 2.1.347，假 repo（scratchpad，專案層 `.claude/settings.json` 註冊把 stdin 寫檔的 PreToolUse(Agent|Task)、SubagentStart、SubagentStop hook），`claude -p --model haiku --setting-sources project --permission-mode bypassPermissions`，派兩個 general-purpose subagent（haiku 兩個都以背景啟動）。

- SubagentStart payload：`session_id`、`transcript_path`、`cwd`、`prompt_id`、`agent_id`、`agent_type`、`hook_event_name`。沒有 `tool_use_id`、prompt、`subagent_type`、parent 欄位，所以只能用 `agent_type` 對 PreToolUse 的 `subagent_type` 配對（R3 的設計成立）。
- PreToolUse(Agent) payload：`tool_use_id`、`tool_input.subagent_type`、`tool_input.prompt`，main 呼叫時沒有 `agent_id`。
- SubagentStop payload：另有 `agent_transcript_path`（`<session>/subagents/agent-<id>.jsonl`）、`last_assistant_message`、`stop_hook_active`、`background_tasks`。
- 背景 agent 也會觸發 SubagentStop，所以紀錄靠 SubagentStop 清掉；30 分鐘 TTL 只是保險。
- 兩個並行同型 agent：這次 PreToolUse 與 SubagentStart 的先後一致（約 40ms 內依序到達），但文件沒有保證順序，同型並行配對仍可能錯，與「Rabbit Holes」的判斷相同。
- 背景 Agent 的啟動結果（tool_result）文字含 `agentId: <id>`，所以 main 的 Agent 呼叫可以不經配對直接對到 child 的 agent_id；R5 優先用它。
- 沒有實測：SubagentStart 在 depth 2 以上由 executor 派出時的 payload（預期相同）；`CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=3` 在 depth 3 拿掉 `Agent` 工具的行為（只依文件）。

## 偏離與補充（Phase 2）

2026-12-15。實作在新檔 `dispatch-state.py`（SubagentStart、SubagentStop 與 admit()）、`agent-dispatch-guard.py`（PreToolUse 呼叫 admit）、`completion-evidence-guard.py`（讀 child 摘要），registry HK-041，測試 `test_dispatch_state.sh`。

- R2：`settings.json` 的 `env` 設 `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=3`。
- R3：記錄放進 `agent-dispatch-guard.py` 的放行路徑，只有通過 R10、R15、R16 後才記，被它擋下的派工不留紀錄。shoal 的 dispatch guard 與本 guard 並行執行，shoal 擋下但本 guard 放行的派工會留下一筆永遠配不到的紀錄，只算 session 總量，30 分鐘後消失。SubagentStart 對不到紀錄（fork、未登記型別）時什麼都不做。
- R4 的計數：per-caller 只算「已配對」或「60 秒內尚在等配對」的紀錄，因為同一則訊息的並行派工在各自的 SubagentStart 之前就已經進 PreToolUse，若只算已配對會讓並行的第 7 個漏過；超過 60 秒仍未配對的紀錄（配對失敗、被別的 guard 擋下）只算 session 總量。deny 訊息依 R29：「等現有 subagent 回報再派，或把工作併進現有的 subagent」。
- fail-open：state 讀不到、寫不了、壞掉、鎖逾時（1 秒）一律不擋，錯誤一行寫進 `~/.claude/state/dispatch/errors.log`；壞掉的檔當成空，下一次寫入自癒。理由：這條只是並行上限，擋錯的代價（派工卡死、main 無法往前）高於漏擋一次；與 R11 那類安全關卡的 fail closed 不同。沒有 `session_id` 的 payload 不記錄。
- hook 逾時：PreToolUse 在 guard 的 5 秒內只做一次小檔案讀寫與 flock（最多等 1 秒）；SubagentStart timeout 5；SubagentStop timeout 8，transcript 超過 10MB 不摘要（記 log）。逾時等於放行，所以沒有任何一支需要自己 deny。
- SubagentStop 若被 stop-gate 的 R32 擋下一次、agent 繼續作業，紀錄在第一次 Stop 就移除（短暫少算一個存活 agent），摘要在第二次 Stop 以完整 transcript 覆寫，`tool_use_id` 沿用前一次摘要。
- 背景 agent 完成通知（`<task-notification>`）進 main 開新回合時，沒有對到 child 摘要（通知格式沒實測是否帶 agent_id），仍照原行為算改檔事件；也就是背景 executor 的內部驗證只在 main 於同一回合、child 已停止時被看到。保守方向，只會多擋。
- R5 實作：SubagentStop 讀 `agent_transcript_path`，用 `completion-evidence-guard.classify()` 分析 child 的 Edit 類工具、tracker 的 Bash 改檔（writes.jsonl 已經用 agent_id 記在 session 目錄）與驗證指令，結果 `{wrote, verified}` 寫進 `dispatch/<session>.json` 的 `done[agent_id]`。驗證只認成功的指令（tool_result 沒有 `is_error`）；內部派的 shoal:verifier / watcher 算驗證，內部再派的可寫入 agent 用它自己的摘要遞迴判斷（巢狀）。main 的 Agent 呼叫對到摘要的方式：tool_result 的 `agentId`，或配對紀錄的 `tool_use_id`。摘要顯示改過檔且驗證在最後改檔之後 → 這個 Agent 算驗證；摘要顯示改過檔未驗證 → 算改檔，訊息點出內部改的檔；沒有摘要或沒改檔 → 原行為。
- 驗證收據（push-receipt）本來就是以 repo tree 為單位寫在 repo 層的收據檔，不分 agent，所以不另外搬；R5 只處理 completion-evidence 看不到 child 內部這一段。
- 沒有做 R6、R7（shoal repo）。

2026-12-16 審查補洞（codex-agy-routing R6 A/B 的 T3）：child 的內部驗證摘要只擔保自己的改動，不再蓋掉 main 或其他 child 先前未驗證的改檔；失敗或被拒的 verifier、watcher 不算驗證；省略 `subagent_type` 的派工紀錄以 `general-purpose` 記錄，配得上 SubagentStart；agentId 取回報文字最後一個；第二次 Stop 摘要失敗時丟掉上一次的摘要。未處理（低）：放行後被其他 guard 拒絕的孤兒紀錄會劫持配對、背景啟動的驗證指令一啟動就算驗證、`tool_use_id` fallback 可能錯配。
