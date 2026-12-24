---
name: codex
description: "用 non-interactive prompt 呼叫 OpenAI Codex CLI，取得 second opinion 或外包 bounded subtask。"
---

# /codex [prompt]

把 `[prompt]` 交給 **codex agent** 執行，把結果壓縮回報。

## 使用範例

- `/codex 幫我審查 src/foo.ts，重點看 race condition` -- 把指定檔丟給 codex 做 code review
- `/codex 為 utils/parser.ts 補 edge case 測試` -- 外包補測試
- `/codex` -- 沒帶 prompt 時改跑 `codex review` 對當前 git diff

## 預設

- 工作目錄：當前 pwd
- 模型、檔位、sandbox 與 worktree 流程一律依 `agents/codex.md`，本指令不另外指定
- 沒帶 prompt：走 `codex review`，審查當前 git diff

## 流程

1. 解析使用者帶入的 prompt（空 = `codex review`）
2. 派 codex agent，brief 寫明任務、工作目錄、屬於審查類或實作類、驗證方式與輸出上限；屬於難題時一併註明
3. 回報結構化結果（依 codex agent 的回報格式）
4. 主對話決定是否採用 codex 的建議；實作類回傳的是 diff，套用步驟依 `agents/codex.md`

## 相關

- `/code-review` -- 用主對話 agent 做 code review
- 同步 second opinion 場景優先用本指令，避免主 context 被 codex 全量輸出佔滿
