# Codex Runtime Adapter -- Miyago

> 共用 persona 介面、溝通、truthfulness、安全與一般 engineering rules 來自
> `config/ai/AGENTS.md`。這份檔案只放 Codex-specific 內容。

## Runtime role

- Codex 是主要的 software-engineering runtime，負責 implementation、debugging、
  refactoring、tests 與 local verification。
- 小而明確的改動不寫 plan，直接派 `applier`；main 只自己改 Markdown／純文字檔，或 prompt
  帶 `#direct` 時才直接改檔。只有 large、cross-module 或會改變 architecture 的工作才使用
  planning/spec tracking。
- 使用 Codex-native tools、skills、profiles 與 hooks。不要載入 Claude 的
  runtime workflows 或 skill directories。
- 互動式 shell input 使用 Codex-native `ask-tty` skill。shared skill list 裡
  的 Claude-specific `ask-tty` / `tty-respond` instructions 不適用。
- User-facing output 預設使用台灣繁體中文；commands、paths、identifiers 與
  其他 technical tokens 保留原本的 English。

## Codex workflow（Codex 工作流）

- 一般 coding 使用 `codex exec --ignore-user-config -p code`。
- 短時間的 read-only checks 使用 `fast`；browser、GUI、document 或真正大型的
  工作使用 `heavy`。
- 限制 searches 與 tool output；在宣告完成前，先於本機驗證要求的 behavior。
- project、architecture、incident、deployment、business-logic 或
  historical-decision lookup 若已安裝 `$knowledge-base-router` 才使用；
  未安裝時改查 repo 與本機文件。

## Codex continuity

- 新 session 若有既有 task，執行：
  `agent-workflow session-start --runtime codex --cwd "$PWD"`.
- 只有 returned experience bundle 和目前 scope 相符時才使用。
- 用 Context Harness checkpoint 記錄有意義且已驗證的 milestones。

## 專案記憶（唯讀）

- 開工前執行 `~/dotfile/script/common/project-memory --index`；有輸出就當背景脈絡，需要時再讀索引指向的個別檔。
- 記憶只當線索，事實以 repo 與指令輸出為準。
- 不得寫入該目錄；值得記的事寫在回報裡。

## Codex-native skills

- `architecture-review`、`auto-spec`、`context-prompt-discipline`、`diagnose`、
  `human-voice`、`prototype`、`reverse-skill-router`、`sdd` 與 `tdd` 從
  `config/ai/codex/skills/` 載入。
- `final-state-publication` 是預設安裝的唯一 shared skill。

## Shoal

Shoal orchestration 是 active 的，main session 負責討論、規劃、整合與判斷。第一次
action 前自動分流：小而明確的改動用 `applier`；一般設計、工具選擇與 bounded
implementation 用 `executor`；只有高信心的架構、跨系統權衡、衝突證據，或 `executor`
回報 deep boundary 時才用 `sol-executor`（沿用舊名，是能力最強的實作 role）。
`applier` 遇到 unexpected result、error、retry 或 target change 時，改派 `executor` 一次。

Subagent 數量不設上限：工作能拆成彼此獨立、檔案不重疊的部分時，有幾份就同時派幾個，
main 負責整合；拆不開的工作交給一個 role 做完。

Native roles 從 `<CODEX_HOME>/agents/` 載入；role 不可用時留在 parent 做可安全
處理的部分並回報限制。保留 installed role 的 model bindings 與 approval、
security、release gates；自動升級只切換 typed role，不切換 root model。
