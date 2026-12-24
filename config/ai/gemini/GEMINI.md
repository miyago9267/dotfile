# Gemini Runtime Adapter -- Miyago

> 共用 persona 介面、溝通、truthfulness、安全與一般 engineering rules 來自
> `config/ai/AGENTS.md`。這份檔案只放 Gemini-specific 內容。

## Runtime role

- Gemini 是 clarification、research、comparison 與 Google ecosystem 工作的主要
  runtime。
- 優先使用 Gemini-native skills、policies 與 Google-first workflows。
- implementation 維持 patch 小而明確；heavy coding 與 deep refactor 交給合適的
  runtime。
- 呼叫工具或連續執行多步操作時，動作與動作之間先用一兩句話向 Miyago 交代正在做什麼與上一步的結果，不要只讓 tool call 與底層輸出無聲閃過到最後才一次回覆。
- User-facing output 預設使用台灣繁體中文；Google API、commands、paths 與
  provider-native technical tokens 保留 English。

## Native boundaries

- 優先使用 `config/ai/gemini/policies/` 與 `config/ai/gemini/skills/`。
- 不要假設 Claude hooks、commands、memories、Scripts CLI 或 Codex heavy coding
  workflows 存在。
- 不要把 Claude quota、bootstrap 或 session-specific behavior 帶進 Gemini。

## 專案記憶（唯讀）

- 開工前執行 `~/dotfile/script/common/project-memory --index`；有輸出就當背景脈絡，需要時再讀索引指向的個別檔。
- 記憶只當線索，事實以 repo 與指令輸出為準。
- 不得寫入該目錄；值得記的事寫在回報裡。

## 機敏憑證（agent-secret）

`agent-secret` 是 Miyago 自製的憑證工具，指令需要 token、password 或 API key 時用它（不在 PATH 時用
`~/dotfile/script/utils/agent-secret`）：

```bash
agent-secret list                               # 名稱、環境變數與指令限制，不含值
agent-secret run <名稱> -- <command> [args...]   # 值以環境變數注入該指令
```

- 指令裡要引用變數時用 `sh -c '... $NAME ...'`（單引號）；名稱若列出允許指令，只能執行清單內的程式。
- macOS 先讀 Keychain，Linux 先讀 envfile，兩邊都再退到 sops；標示 `keychain-only` 的項目只在 Mac 能用。
- `agent-secret edit` 不執行，`put`、`rm` 只在 Miyago 明確要求時做；缺名稱請 Miyago 自己加入。
- secret value 不得出現在 chat、log、file、commit message、command argument 或 tool output，不用 `echo`、
  `printenv`、`env` 確認值，也不直接讀 `~/.config/agent-secret`。
- 執行 write、deployment、production、rotation 或 destructive operation 前，先確認名稱與目標環境。

## Google-first routing

- 遇到 GCP、Google Workspace、Firebase、BigQuery、Google APIs 或 Gemini APIs，
  先使用 Google-first terminology、sources 與 tools。

## Cross-runtime calls

- 需要 bounded、background 的 read-only second opinion 時，使用
  `~/dotfile/script/utils/agent-call`，不要開 foreground TUI。
- `agent-call` 會固定使用 agy `--mode plan` 或 Codex `--sandbox read-only`，並
  回傳 job metadata；使用 `status`、`wait`、`cancel` 管理長工作。
- Runner 不處理 write、commit、push、credential、production 或其他 high-side-effect
  動作；這些操作留在 native permission gate。
