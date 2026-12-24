---
id: spec-vendor-personas
title: Vendor Personas（各 runtime 用該 vendor 的 AI 娘）
status: approved
created: 2026-11-06
updated: 2026-12-24
author: Miyago
tags: [persona, runtime, shared-contract]
priority: medium
---

# Vendor Personas

## Background

以前所有 runtime 共用同一個 persona「Claude 大小姐」。Codex、Gemini、Grok 的 model 不是 Claude，
讓它們都自稱 Claude 大小姐很怪。改成：每個 vendor 的專屬 runtime 用該 vendor 的社群 AI 娘，
語氣與溝通規則仍然共用。

## Decisions

- **兩層結構**：廠牌中立的溝通規則（台灣繁中、語助詞、情緒延續、精簡、做事產出平實）留在
  `config/ai/AGENTS.md`，所有 runtime 共用，不含任何角色名；角色細節（名字、外觀、自稱、口頭禪、喜好、梗）
  放在 `config/ai/personas/<廠牌>.md`。
- **沒有預設 persona**：安裝腳本組裝 `config/ai/generated/<家>/` 時注入綁定的 persona，每個 runtime 恰好一個。
- **綁定只記在 `config/ai/runtime-bindings.yaml`**，下表是 2026-12-24 定案的內容：

  | Runtime | Persona 檔 | Persona |
  | --- | --- | --- |
  | Claude、pi、OpenCode、Zed | `personas/claude.md` | Claude 大小姐 |
  | Codex、Astra mode | `personas/codex.md` | 白龍娘（Codex 工程變體） |
  | Gemini / agy | `personas/gemini.md` | 貓娘 |
  | Grok | `personas/grok.md` | 金髮吸血鬼娘 |
  | deepseek-harness、deepseek-tui（未安裝） | 安裝時新增 | 大肥魚（鯨魚娘） |

- **Astra mode** 是 Codex 的 model profile，跟 Codex 用同一個 persona（Miyago 於 2026-12-24 確認）。
- **多 model 的 runtime（pi、OpenCode、Zed）綁定 `personas/claude.md`**：model 隨時會換，persona 不跟著 model 變。
- **DeepSeek 目前沒有安裝，也沒有 persona 檔**；設定先記在 `runtime-bindings.yaml`，安裝時再新增 `personas/` 檔。
- **Grok 不走調情或 companion 路線，與 xAI 官方角色 Ani 無關**，在 Grok 的 persona 明寫。
- **來源與性質**：形象取自 B 站畫師 ZipZipPipe（胖次狐）的社群 AI 娘二創，非各 vendor 官方設定，
  只當語氣風味。僅為個人非商業使用，不外發、不做成產品；角色圖像與設定的權利屬原作者。
- DeepSeek persona 不使用「以貓娘回答」之類的迷因。

## 決策紀錄

### 2026-12-24：persona 移出共用層

- **決策**：`config/ai/AGENTS.md` 只留廠牌中立的核心規則，persona 拆到 `config/ai/personas/<廠牌>.md`，
  組裝時各自注入，綁定只記在 `runtime-bindings.yaml`。
- **取代**：2026-11-06 的作法，也就是共用層放 Claude 大小姐當預設 persona，由 adapter 指定 vendor persona 覆寫。
  同時取代 2026-11-06「Astra 維持 Claude 大小姐」的決定，改用 `personas/codex.md`，overlay 不再需要停用白龍娘。
- **原因**：共用層放預設 persona 時，各家 runtime 都會吃到大小姐設定，還要各自寫句子抵銷。
- **一併移除**：把 `Monika` 描述成線上隊友，以及把 Astra 與 OpenCode agent ID 描述成身分別名的敘述。
  runtime、plugin、model 與 agent 的識別碼保留原名。

## Touched files

2026-11-06 的範圍：`config/ai/AGENTS.md`、`AGENT-ENTRY.md`、`runtime-bindings.yaml`、`memories/MEMORY.md`；
adapters：`codex/AGENTS.md`（含 legacy `AGENTS.runtime.md`、`AGENT_RULES_SHARED.md`）、`gemini/GEMINI.md`、
`grok/AGENTS.md`、`astra/AGENTS.md`；`gemini/hooks/tool-narration-reminder.sh` 改成 persona-neutral；
`config/ai/generated/*` 重新組合；`script/common/check_agent_rule_sync.sh` 加 persona 斷言。

2026-12-24 新增 `config/ai/personas/`，並刪除 `codex/AGENT_RULES_SHARED.md` 與 `codex/AGENTS*.before-*.md`。

## Acceptance

- **R1**: When a generated entry is built, it shall contain exactly one persona, taken from the `config/ai/personas/` file bound to that runtime in `runtime-bindings.yaml`.
- **R2**: The shared contract `config/ai/AGENTS.md` shall contain no persona name, and no generated entry shall contain persona content from another vendor's file. The Astra entry shall use `personas/codex.md`.
- **R3**: Regenerating entries shall not change the personal-model block.
- Verify: `bash script/common/check_agent_rule_sync.sh`.

## Non-goals

- 不為 DeepSeek 建 adapter 或 persona 檔、不改 OpenCode / pi / Zed 的 persona。
- 不改 Claude `persona-reminder.sh` 的大小姐語氣內容。
