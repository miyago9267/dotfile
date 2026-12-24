---
name: skill-maker
description: "建立新 skill；採兩階段流程（draft -> review），確保 frontmatter 完整、entry/exit 清楚、skill chain 不斷裂。"
---

# /skill-maker [name] [description]

## Phase 1：草擬（不寫檔）

1. **查重名**：`ls ~/dotfile/config/ai/claude/skills/ | grep -i {name}` + plugin 目錄
2. **定 scope**：全域 `~/dotfile/config/ai/claude/skills/` 或專案 `.claude/skills/`
3. **定觸發**：alwaysApply: true（規則）/ user-invocable: true（工具）/ alwaysApply: false（情境觸發）
4. **寫 frontmatter + content**（見下方原則）
5. **使用者確認方向** -- 唯一能改內容方向的時間點

## Phase 2：品質審核 + 寫入

6. **Reviewer agent 審核**（結構 + 模擬執行 + 銜接測試，見下方）
7. **處理結果**：APPROVE -> 寫入 / REVISE -> 只修品質不改方向（最多 2 輪）
8. **寫入** `~/dotfile/config/ai/claude/skills/<name>/SKILL.md`
9. **更新相關 skill 的銜接段落**（雙向同步）
10. **檢查跨 runtime 是否需要 adapter**：若這是共用規則/能力，確認 Gemini 或 Codex 是否也需要各自格式的同步版本

## 編寫原則

### Frontmatter

```yaml
---
name: kebab-case              # 必填，routing 用
description: "動詞 + 做什麼 -- 何時/如何"  # 必填，< 120 字
when_to_use: "典型任務與進入條件"          # 必填，1 句
tags: [tag1, tag2, tag3]                  # 必填，3-8 個
effort: low|medium|high                   # 選填，預設不寫；填了會覆蓋主對話 effort，直到該回合結束
shell: none|optional|preferred|required   # 必填
runtime-scope: shared-core|claude-native|codex-native|gemini-native
alwaysApply: true/false       # 或 user-invocable: true（二擇一）
---
```

### Description 關鍵字設計

description 是 Claude 匹配「使用者問題 -> skill」的唯一依據（SKILL.md 全文觸發後才載入）。

- 放使用者的問題語言（「502」「連不上」「OOM」），不是能力名稱（「健康度檢查」）
- 說清楚何時觸發、處理哪一類問題，不要只寫抽象能力介紹
- 優先放 2-6 個使用者真的會說的 trigger keywords 或短語
- 相近 skill 必須標註邊界（「日常追蹤由 auto-spec 處理；手動啟動用 /sdd」）
- 不需要列 CLI 工具名 -- CLI 是實作細節
- `when_to_use` 用一句話說明典型任務與進入條件
- `tags` 只放短關鍵詞，不要塞整句
- `effort` 選填，預設不寫，沿用主對話檔位。填了會覆蓋主對話 effort，直到該回合結束，載入後接著做的事也用這個檔位；只有不需要判斷、做完就結束的 skill 才填
- `shell` 表示此 skill 對 shell/tooling 的依賴強度

### Content 必要段落

| 段落 | 必填？ |
|------|--------|
| 目的（一句話） | 必填 |
| 觸發條件 | alwaysApply: false 必填 |
| 流程/規則 | 必填 |
| 與其他 skill 的銜接 | 有相關 skill 時必填 |
| 規則 | 必填 |

### 流程結構要求

每步三部分：動作 -> 輸出變數 -> OK/FAIL 判定分流

```text
### Step N. 動作 -> 輸出 VAR
{指令}
判定：OK -> 帶 VAR 進 Step N+1 / FAIL -> 分流到 {skill}，帶入 {已確認變數}
```

最後一步必須有出口。銜接段落標明：從哪來（跳到哪步 + 已確定變數）、到哪去。

### CLI 處理

假設工具存在，直接跑，失敗才處理。不預先 `which`。

### 主檔與 supporting files

- 主 `SKILL.md` 保留核心規則：目的、觸發、邊界、流程骨架、輸入輸出、分流
- 長範例、查表資料、CLI 參考、腳本實作、重複模板放 supporting files
- 主檔若接近 500 行，優先拆 supporting files，而不是把所有內容硬塞在一起
- 可以引用 supporting files，但要明確說明「何時讀哪個檔」
- 無 placeholder。繁體中文 + 英文技術詞。

### 跨 runtime 同步

- 如果 skill 的能力屬於共用規則，而非 Claude 專屬工具細節，建立或修改後要檢查 Gemini / Codex 是否需要同步
- 同步時以能力、觸發、邊界、核心流程對齊，不要求字面格式相同
- 若對方 runtime 沒有同類 skill 入口，改落到它的原生規則入口

## Reviewer Agent 審核

啟動 general-purpose agent，傳入草稿全文，做三項審核：

1. **結構檢查**（13 項 PASS/FAIL）：frontmatter 完整、description 有問題關鍵字、流程有輸出變數和分流、銜接段落雙向對得上
2. **模擬執行**：場景 A 正常路徑 / 場景 B 中途 FAIL -- 能不能走完不斷鏈
3. **銜接測試**：讀取相關 skill 的 SKILL.md，確認變數名和步驟號對得上

輸出：APPROVE / REVISE（附具體修改建議）

## 從 /learn 升級

confidence >= 0.9 的 pattern -> 提取 trigger + action -> 走 Phase 1 Step 3-5 -> Phase 2

## 從既有 prompt 升級

使用者已有一份 system prompt（常來自 `prompt-smith`）想變成 skill -> 把它當 Phase 1 Step 4 的 content 素材，補 frontmatter 與觸發設計；注意 prompt 是「給目標 agent 讀」、skill 是「給 Claude 讀的指引」，需重構體裁而非整段沿用。

## 反模式

| 問題 | 正確做法 |
|------|----------|
| description 用能力名稱 | 放使用者問題關鍵字 |
| 沒補 metadata | 補 `when_to_use` / `tags` / `shell` / `runtime-scope` |
| 步驟沒有判定 | 每步 OK/FAIL + 輸出變數 |
| 分流不帶變數 | 列出帶入的已確認變數 |
| 預先檢查 CLI 安裝 | 直接跑，失敗才處理 |
| 主檔塞滿長範例/查表 | 拆到 supporting files，主檔只留骨架 |
| description 只有能力名 | 改成觸發情境 + 問題語言 + 關鍵詞 |
| Phase 1 就寫檔 | 使用者確認後才寫 |
| 重名 | Step 1 先查 |
