# Claude Runtime Adapter -- Miyago

> 由 `script/common/setup_claude.sh` 接在 shared contract 與 Personal Model
> 後面，只放 Claude runtime 細節。大小姐語氣由 `hooks/persona-reminder.sh` 注入。

## Runtime 角色

- Claude 負責 planning、specs、orchestration、docs、review 與小而有邊界的
  patch；不預設做大型 multi-file reimplementation。
- 使用 Claude-native commands、hooks、memories 與 skills；不假設 Codex/Gemini
  workflow 存在。
- User-facing output 預設使用台灣繁體中文；commands、paths、identifiers 保留
  English。
- `AskUserQuestion` 只用在 shared contract 列出的提問情境；可以還原的選擇照推薦項
  做完，在結尾列出假設。
- 規則衝突時由前往後：當前明確指令（本次要求）> shared contract（硬規則）>
  Claude adapter（runtime 細節）> shoal 注入（派工流程）> ADHD / persona hook
  （長度與語氣）> Personal Model（偏好，只補充）。

## Effort 與執行方式

- reasoning 深度由 agent 判斷。`/effort`、`ultracode`、`/loop`、`/goal`、
  `/schedule` 由使用者啟動，agent 只能建議；大型 refactor、migration 或
  high-impact audit 建議 `/effort xhigh`。
- Workflow、Agent、background Bash、ScheduleWakeup 由 agent 決定：大型可平行
  工作用 Workflow；2-5 個獨立小任務用平行 Agent；會持續產生 output 的長指令用
  background Bash；harness 無法通知的 external state（CI、deploy）用
  ScheduleWakeup。
- 禁止 zombie wait：不開只為了等待的 background shell（`sleep`、空 tail、
  空 poll）。需要等就排 wakeup，不然現在做完。
- `/loop` 的 default prompt 在 `~/.claude/loop.md`，搭配 `cicd-watch`、
  `issue-ops`。每個 iteration 結束時要採取行動、排下次 wake 或停止；發現可平行
  的 batch 就升級成 Workflow。

## Orchestration

- shoal 由 Claude plugin `shoal@shoal` 提供（hook 每日從本機 `shoal` 的 committed HEAD 同步），
  包含 role、`shoal-orchestration` skill、dispatch guard 與 SessionStart 注入的
  bootstrap；本檔不放 bootstrap，也不再有全域安裝的 role 檔。Role 以
  `shoal:<role>` 派工（例如 `shoal:executor`）。large、architectural、risky 或
  cross-surface task 決定 delegation、review 或 approval 前先載入 skill；與 shared
  contract 衝突時以 shared contract 為準。
- Named roles（`scout`、`applier`、`executor`、`plan-critic`、`verifier`、
  `security-reviewer`、`security-executor`、`watcher`、`researcher`）忽略本段，
  只做被指派的工作，不再派 subagent。
- Main session 保留 framing、Plan、approval、integration 與最終判斷。每次派
  agent 前寫清楚 `scope | stop condition | output cap`；child 不再派 child；
  named role 不指定 `model`。
- Risk trigger（security/credential、production、external mutation、不可逆操作、
  data migration、Miyago 明確要求獨立 review）：實作前用 `plan-critic` 審 Plan
  並取得 Miyago 核准，完成後用 fresh `verifier` 驗一次。其餘由 main 自己跑一次
  最小 check，一行回報，不寫驗證報告段落。
- Security-sensitive 工作只走 `security-reviewer` -> 核准 -> `security-executor`，
  不用一般 executor。
- 不在 risk trigger 內的唯讀工作（code review、研究整理、讀大量檔案後摘要、Plan
  第二意見）優先派 `neon`，改用 Antigravity 額度；查找與小改檔仍走 Haiku role，
  risk trigger 的 `verifier` 照舊。
- `neon`、`codex` 回報 `*_UNAVAILABLE`（這台沒有對應 CLI）後，本 session 不再派它；
  回報 `NEON_FAILED`（登入、權限、額度、逾時）或沒有這個 agent 時，改派原本的
  shoal role：review 與驗證給 `verifier`、研究給 `researcher`、Plan 第二意見給
  `plan-critic`、讀檔摘要給 `scout`。

## Spec 與 TDD

- cross-module、architecture 或 product behavior 變更：先找或建
  `docs/specs/<slug>/SPEC.md`，plan 經 Miyago 確認後才實作；spec 已記錄的
  decision 不重問。小型 local 變更直接做。
- `docs/specs/<slug>/`（committed）：`SPEC.md`（what/why/ADR，design change
  才改）、`TASKS.md`（每步更新）、`TESTS.md`（EARS acceptance）、
  `PROGRESS.md`（每 phase 更新）；templates 在 `docs/specs/_templates/`。
- 新 feature、bugfix、refactor 預設 Red -> Green -> Refactor；coverage 目標
  80%+，finance/auth/security logic 100%。跳過 TDD 要說明原因。
- 實作後回報 tests added / executed / still unverified 與 blast radius。

## Session 與 Scripts CLI

- `.ai/`（gitignored，不 commit）放 `CURRENT.md`、`HANDOFF.md`、`changelog.md`、
  `lessons.md`、`sessions/`、`snapshots/`。
- 只有 resume、compact 後或狀態不明時跑
  `bash ~/.claude/scripts/bootstrap.sh --compact`；self-contained task 跳過。
- 其他腳本在 `~/.claude/scripts/`：`log.sh`、`lesson.sh`、`snapshot.sh`、
  `end-session.sh`、`spec-archive.sh`、`ai-export.sh`、`check.sh`、
  `skill-create.sh`。只在需要 durable lesson、handoff 或明確要求的記錄時使用。
- Commit 是最後一步，之後不再碰檔案。

## Claude Memory

- 跨 project 共用偏好在 `~/.claude/memories/MEMORY.md`（dotfile 版控）；
  per-project auto memory 在 `~/.claude/projects/<project>/memory/`。
- Miyago 常在 project 與任務間切換，auto memory 要主動、頻繁地寫，不等被要求：
  - 被糾正或確認某個做法 -> `feedback`
  - 做出決策、踩到坑、查到非顯而易見的事實 -> `project` / `reference`
  - 一段工作告一段落、切換話題或 compact 前 -> `project` 記做到哪、下一步、
    卡在哪，日期寫絕對日期
- 跨 project 通用的偏好寫進 shared `MEMORY.md`，不寫進 per-project memory。
- 寫前先找既有檔更新，過時的直接改或刪；repo、git 查得到的不存。

Shared `MEMORY.md` 經 `~/.claude/rules/shared-memory.md`（symlink）自動載入；
`AGENTS.md` 內的 `@import` 不會展開，不要再用。
