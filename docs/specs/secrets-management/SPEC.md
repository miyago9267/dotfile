---
id: spec-secrets-management
title: Dotfile Secret 管理（age + sops）
status: in-progress
created: 2026-03-19
updated: 2026-12-02
author: Miyago
approved_by:
tags: [secrets, age, sops, security, cross-platform]
priority: high
---

<!-- markdownlint-disable-next-line MD025 -->
# Dotfile Secret 管理（age + sops）

## Background

環境變數中的 token/key 無法上版控，換機器時容易遺失。
Miyago 目前沒有專門的密碼管理器，token 散落各處，常常忘記。

需要一個方案讓 secret 安全地跟著 dotfile repo 走。

## Requirements

1. Token/API key 加密後可安全 commit 進 dotfile repo
2. 換機器時只需攜帶一把 age private key 即可解密所有 secret
3. 日常使用低摩擦 -- 可由使用者顯式載入解密後的環境變數
4. 支援 macOS 和 Linux（Windows 為 nice-to-have）
5. 新增/修改 secret 的操作簡單直覺

## Non-goals

- 不做團隊多人共享 secret（只有 Miyago 自用）
- 不在執行時呼叫雲端密碼管理服務。2026-12-02 起 1Password 是 agent secret 的正本，
  但只經 `agent-secret sync` 同步到 Keychain 或工作站的 envfile（ADR-7）
- 不重建 KeePassXC 式的 vault 或 master password cache daemon。`agent-secret` 自
  2026-10-05 起改以 macOS Keychain 與 sops + age 為 backend（ADR-5）；既有的
  KeePassXC 資料與舊 broker 原樣保留，不搬移也不刪除
- 高權限或正式環境 secret 不放進 `tokens.enc.yaml` 這個本機開發 bundle

## Architecture

### 工具選擇

| 工具 | 用途 |
| --- | --- |
| `age` | 加密/解密引擎，取代 GPG |
| `sops` | 結構化 secret 編輯器，支援 yaml/json/env |

### 目錄結構

```text
secrets/
  .sops.yaml              # sops 設定：指定 age public key 作為 recipient
  tokens.enc.yaml         # 加密的 secret 檔（安全上版控）
  README.md               # 使用說明

~/.age/
  key.txt                 # age private key（絕對不上版控）

~/.env.secrets            # 解密後的 env 輸出（gitignored，runtime 用）
```

### 檔案格式

`tokens.enc.yaml` 解密後的邏輯結構：

```yaml
github:
  token: <encrypted value>
  packages_token: <encrypted value>
openai:
  api_key: <encrypted value>
typesafe:
  api_key: <encrypted value>
```

`sops` 的 metadata 會由工具放在加密檔案中，不列入這個邏輯 schema。

Export contract：

- `github.token` 變成 `GITHUB_TOKEN`。
- `openai.api_key` 變成 `OPENAI_API_KEY`。
- `typesafe.api_key` 變成 `TYPESAFE_API_KEY`。
- 目前 parser 只支援兩層 YAML 和單行 scalar value。
- 第二層不要重複第一層前綴，例如不要寫 `github.github_token`。

### 工作流程

#### 初始化（一次性）

```text
1. brew install age sops
2. sec init
3. 用 `sec edit` 編輯 `secrets/tokens.enc.yaml`
4. 確認 `.gitignore` 排除 `~/.env.secrets`
```

#### 新增/編輯 secret

```bash
sec edit
```

#### Shell 載入

顯式載入：

```bash
sec reload
source ~/.env.secrets
```

不要在每個 shell 啟動時無條件 source 全部 secret；需要最小權限時，改用
`agent-secret` 的 process injection（ADR-5）。

#### 換機器

```text
1. git clone dotfile repo
2. 從安全管道（AirDrop / USB / 1Password）複製 ~/.age/key.txt
3. 跑 setup script
4. 執行 `sec reload`，只在需要的 shell 內 source `~/.env.secrets`
```

## ADR

### ADR-1: 選擇 age 而非 GPG

- age 設計簡單，一個 key file 搞定
- GPG 需要管理 keyring、trust model、subkey，過度複雜
- age key 是純文字，備份容易

### ADR-2: 效能策略 -- 解密快取

shell 啟動時每次跑 `sops -d` 會有約 200-300ms 延遲。
採用快取策略：

- `sec reload` 時解密寫入 `~/.env.secrets`
- 由使用者在需要的 shell 內 source 快取檔
- 提供 `sec reload` 手動刷新
- 快取檔權限設為 `600`

### ADR-3: 加密檔案格式選 YAML

- YAML 支援巢狀分類（github/openai/cloud）
- sops 對 YAML 的支援最成熟
- 比 .env 格式更有組織性

### ADR-4: Bundle 與 `agent-secret` 的分工

2026-10-05 改寫：原本的分工對象是 KeePassXC `agent-secret`，由 ADR-5 取代。

- 本機開發、低風險、需要多個 key 一次載入 shell 的工作使用 `tokens.enc.yaml`
  bundle（`sec reload` + 顯式 source）。
- 需要 process-level injection 的 key 使用 `agent-secret run <alias> -- <command>`：
  一次只把一個值注入一個被允許的指令。
- 高權限或正式環境的 key 用 `keychain-only` tier，只存在 macOS Keychain，不進任何
  sops 檔，也不進 dotfile repo。
- 同一把 key 不同時放在兩個來源，避免 rotation 後不同步。`agent-secret put` 會在
  sops 已有同名項目時拒絕，`agent-secret doctor` 會列出兩邊都有的 alias。

### ADR-5: `agent-secret` 改用 Keychain 優先、sops + age 次之（2026-10-05）

決定（Miyago 原話）：「那就是 keychain，然後用 1 來當主力，只是就是如果 keychain
有就會優先用 keychain」。其中的「1」是當時選項裡的 sops + age。

落實方式：

- Broker 是 `script/utils/agent-secret`，進 dotfile 版控，macOS 與 Linux／WSL 共用；
  同目錄的 `agent-secret2` 是指向它的 symlink 別名。2026-10-05 起 `~/bin/agent-secret`
  與 `~/bin/agent-secret2` 都指向新 broker；舊的 KeePassXC 版腳本仍在
  `~/.codex/skills/miyago-secret-vault/scripts/agent-secret`，可經
  `~/bin/agent-secret-keepassxc` 使用，作為觀察期的備份。過渡期已結束：原本檔名帶 `2`
  是為了避免 `script/utils`（在 `PATH` 上）的 `agent-secret` 讓既有 wrapper 的
  `command -v agent-secret` 提前解析到新 broker，切換後不再有此顧慮。
- Alias 表固定在 `~/.config/agent-secret/aliases.tsv`（不進版控，範例見
  `script/utils/agent-secret.aliases.example.tsv`），格式
  `alias|tier|env_name|allowed_commands`。家目錄從帳號資料庫取得，不看 `HOME`；
  表與 backend 的路徑都由它推導，沒有任何環境變數開關。
- 對呼叫端環境的隔離：shebang 是 `#!/bin/bash -p`（不 source `BASH_ENV`、不匯入
  環境裡的函式），不在 privileged 模式就拒絕執行，所以不能用 `bash <script>` 啟動；
  `PATH` 在開頭換成固定的系統路徑，呼叫端的 `PATH` 只在最後 `exec` 被允許的指令時
  還給它；取得值之後只剩 `export` 與 `exec` 兩步。
- 解析順序：先查 Keychain（generic password，service `agent-secret`，account 為
  alias）；只有確認是「找不到」（`security` exit 44）才查
  `secrets/agent.enc.yaml` 內以 alias 為 key 的值。上鎖、使用者拒絕、-25308、
  解密失敗等其他錯誤一律 fail closed，不落到下一層。每次在 stderr 印 alias 與
  使用的 backend，不印值。
- 兩個 tier：
  - `keychain-only`：只查 Keychain，永不查 sops；非 macOS 上 fail closed。意義只有
    「值只存在這台 Mac 的 login Keychain，不進 repo、不同步到其他機器」。它不提供
    讀取時的確認：`put` 以空的信任清單（`-T ""`）建立項目，但 2026-10-05 實測不會跳
    確認視窗（見「尚未處理」）。真正的限制只來自 `allowed_commands` 列出的絕對路徑。
  - `sops`：主力。值放在 `secrets/agent.enc.yaml`，跟著 dotfile repo 走；Keychain
    有同名項目時當成本機 override 優先使用。Linux／WSL 沒有 Keychain，直接查 sops。
- 指令限制一句話：有列出絕對路徑才有限制；`*` 與簡易模式（ADR-6）都沒有限制。
  - `allowed_commands` 是絕對路徑清單時，broker 把指令解析成絕對路徑後比對，不符
    即拒；`env`、`printenv`、shell、常見直譯器即使列在清單內也拒絕（內建拒絕清單）。
  - `allowed_commands` 是 `*` 時不檢查指令，也不套內建拒絕清單。那份清單本來就擋
    不住包裝型或能讀環境的工具（實測 `caffeinate printenv`、`jq -rn '$ENV.X'`、
    `git -c alias.x='!printenv X' x` 都印得出值），保留只會造成「看起來有限制」的
    錯覺；舊 broker 的 alias 以 `*` 移植過來後，`env JEV_ENABLE=1 codex`、`npx ...`
    這類既有呼叫也必須照常可用。`doctor` 會列出哪些 alias 是 `*`。
- 值只經過 stdin、pipe 與 `export`，不進任何行程的 argv。寫入 Keychain 走
  `security -i` 從 stdin 讀指令搭配 `-X <hex>`，單一值上限 1024 個可列印 ASCII
  字元（`security -i` 的行緩衝限制）；更長或多行的值放 sops。
- 不重建 cache daemon：Keychain 的授權由 macOS 管，sops 每次解密單一 key。

`agent.enc.yaml` 與 `tokens.enc.yaml` 分開的原因：

- `tokens.enc.yaml` 會被 `sec reload` 整份解密成 `~/.env.secrets` 再 source 進
  shell，`sec show`／`sec export` 也是整份輸出。agent 用的值放進去，就等於每個
  shell 與每個子行程都拿得到，process-level injection 失去意義。
- 兩者 schema 不同：`tokens.enc.yaml` 是兩層 YAML 加大寫 export contract；
  `agent.enc.yaml` 是一層的 `alias: value`，由 broker 以 `--extract` 單獨取一個 key。
- 權限邊界不同：Claude 的 `secret-guard` hook 擋 `sec show`、`sec export`、
  `sec edit`、`agent-secret edit`，以及任何目標在 `~/dotfile/secrets/` 的 `sops`；
  agent 只能透過 broker 拿到單一值。

### ADR-6: `agent-secret` 的簡易模式（2026-10-05）

決定（Miyago 原話）：「等一下太麻煩了吧，我只想存進我的keychain然後讓agent可以調用
而已，不就一個key name一個value的事情嗎」。同日另一則指示：「我想要從agent-secret
移植到2代了，舊的東西幫我搬，同時順便做簡單版後安裝給agent使用」。

規格：

- 命名空間由名稱的寫法決定，不會重疊：大寫環境變數寫法（`^[A-Z][A-Z0-9_]*$`）是
  簡易模式，不需要登記，名稱本身就是注入的環境變數名稱；小寫加 `-`
  （`^[a-z0-9][a-z0-9-]*$`）是 ADR-5 的已登記 alias，行為不變。`env_name` 的拒絕
  清單（`PATH`、`HOME`、`LD_*`、`DYLD_*` 等）同樣套用在簡易模式的名稱上。
- `put NAME`：從 stdin 讀值寫進 Keychain（service `agent-secret`、account 為 NAME），
  一般 ACL，不加 `-T ""`；值的限制與已登記的 `put` 相同。
- `run NAME -- <command>`：解析順序同 `sops` tier（Keychain 優先，確認找不到才查
  `agent.enc.yaml` 內以 NAME 為 key 的值，其他錯誤 fail closed）。不讀 alias 表，
  所以表不存在或是空的也能用。不檢查 `allowed_commands`，也不套內建拒絕清單，
  `sh -c '... $NAME ...'` 可以用。
- `rm NAME`：刪除簡易模式在 Keychain 的項目；對已登記的 alias 會拒絕。
- `list`：分成 registered 與 simple 兩段。簡易模式的名稱來自 `security dump-keychain`
  （不帶 `-d`，只輸出屬性、不讀密碼、不跳授權視窗）篩出 service 完全相同的 generic
  password，加上 `agent.enc.yaml` 裡大寫的頂層 key。`doctor` 列出簡易模式的數量。
- 非 macOS：簡易模式只走 sops；`put` 與 `rm` 拒絕並說明要用 `edit`。
- Broker 對呼叫端環境的隔離（`-p`、固定 `PATH`、家目錄來源、值不進 argv）對兩種
  模式都一樣。

取捨：

- 簡易模式下 agent 可以讀到值：取得值的指令沒有限制，`sh -c 'echo $NAME'` 就印得
  出來。風險等級與既有的 ambient export（`source ~/.env.secrets`）相同，但範圍從
  「整個 shell 的生命週期、所有子行程」縮小到「單一指令的執行期間」，而且每次取用
  都在 stderr 留下名稱與 backend。
- 嚴格模式保留給 production 與高權限項目：在 alias 表登記，並在 `allowed_commands`
  列出明確的絕對路徑。限制只有「只有指定程式拿得到值」這一道；`keychain-only` 另外
  保證值不進 sops 與 repo，但不提供讀取時的確認（2026-10-05 實測不會跳確認視窗）。
  `keychain-only` 加 `*` 沒有任何讀取限制，`doctor` 會對這種組合提出警告。
- `secret-guard` hook 不為簡易模式放寬任何規則；它擋的是直接讀 Keychain 與解密
  `~/dotfile/secrets/`，不看 `agent-secret run` 後面接什麼指令。

### ADR-7: 1Password 當正本，同步到 Keychain 與工作站（2026-12-02）

狀態：Miyago 2026-12-02 核准。broker、guard 與離線測試已實作，fresh verifier 判定
離線驗收 CONFIRMED；實機驗收待 Miyago 執行。

決定（Miyago 2026-12-02 的四個選擇）：

1. 用 1Password 取代 agent-secret 的儲存層，但保留 `agent-secret` 指令與介面，
   呼叫端不改。
2. `keychain-only` 的六個項目（`claude-eval`、`production-gcp-openvpn`、
   `rms-db-readonly`、`pms-stage-db`、`production-db3`、`rms-master-1`）維持只在這台
   Mac 的 Keychain，不進 1Password。
3. 執行時不呼叫 1Password。1Password 是正本，Miyago 在自己的終端機跑
   `agent-secret sync`（Touch ID 一次）把值寫進 Keychain；`run` 照舊只讀 Keychain。
4. Linux 工作站由 Mac 推送：在 Mac 跑 `agent-secret sync --push <host>`，值經 ssh 的
   stdin 交給工作站現有的 `agent-secret put` 寫進 envfile。同步 `Agent` vault 的全部
   項目，不另外篩選；工作站不裝 op，也不輸入 master password。

排除「執行時用 service account 直接讀」的原因（2026-12-02 查證與實測）：

- 桌面 App 整合的授權不跨 shell：Touch ID 通過 5 分鐘後，另一個 Bash 呼叫跑
  `op whoami` 就是 not signed in。官方文件：每個新的終端機要重新驗證，閒置 10 分鐘
  失效，最長 12 小時，不能調整。MCP 啟動與背景 agent 因此無法走 App 整合。
- Service account 在 Individual 方案每個帳號每天 1000 次讀寫（所有 token 共用），
  `op read` 用名稱定位一次扣 3 次，一天約 330 次；用完後 24 小時內 MCP 起不來。
  另外要處理 token 保管、到期、`OP_CONNECT_*` 環境劫持與錯誤分辨。

現況（2026-12-02 `agent-secret list`）：21 個名稱全部已在 Keychain；sops 只剩
`DEVELOP_MYSQL_PWD`（Keychain 也有）。要搬進 1Password 的是 15 個：`sops` tier 的
六個已登記 alias（`redmine`、`gitlab-aluo`、`gitlab-dunqian`、
`cloudflare-dunqian-itrd`、`github-personal`、`typesafe-api`）與九個簡易模式名稱。

規格：

- 1Password 新增 vault `Agent`，一個名稱一個 Password 項目：標題就是 alias 或簡易
  模式名稱（大小寫逐字相同），值放在 `password` 欄位。
- `agent-secret sync [--push <host>]`（只支援 macOS，Linux 與 Windows 拒絕）：
  - 寫入目標：不帶 `--push` 寫這台 Mac 的 Keychain（`backend_store put`）；帶
    `--push <host>` 只寫工作站，不碰本機 Keychain。下文的「寫入目標」指這兩者之一。
  - 以固定的絕對路徑呼叫 `op`，依序找 `/opt/homebrew/bin/op`、`/usr/local/bin/op`。
    呼叫前在 subshell 內清掉全部 `OP_*`、proxy 變數與 `XDG_CONFIG_HOME`，`HOME` 設成
    帳號資料庫的家目錄；每次呼叫都帶 `--cache=false`。登入靠桌面 App 整合，第一次
    呼叫 op 時跳 Touch ID。
  - op 與 ssh 的路徑跟 `_sops` 一樣放在 broker 內部變數，測試可以換成 fake binary；
    呼叫一律經 `_op`、`_ssh` 包裝，環境清理寫在 `_op` 裡。
  - `--push` 的寫法：
    - `<host>` 必須符合 `^[A-Za-z0-9][A-Za-z0-9._-]*$`，也就是 `~/.ssh/config` 裡的
      Host 名稱，不接受 `user@`，開頭也不能是 `-`。
    - 每個名稱各開一條連線：
      `/usr/bin/ssh -T -o BatchMode=yes <host> '~/dotfile/script/utils/agent-secret put <NAME>'`，
      值從 ssh 的 stdin 送出，不進 argv。`<NAME>` 已經通過命名規則，放進遠端指令
      字串是安全的。
    - 工作站的 `put` 不用改：stdin 不是 tty 時它讀 stdin；sops 同名檢查、alias 表、
      envfile 權限都由它自己判斷，拒絕時 exit 非 0，這邊就記成 failed。
  - 開頭依序檢查，任一失敗就整個中止、什麼都不寫、exit 1：
    - `as_check_table`；
    - 帶 `--push` 時，`<host>` 格式正確，而且 `ssh -T -o BatchMode=yes <host> true`
      成功；
    - `op item list --vault Agent --format json` 成功；
    - 以 `/usr/bin/jq` 解析成功。
    jq 只輸出標題符合兩種命名規則之一的 `id<TAB>title`，含換行或 tab 的標題因此
    不會進入比對。不符合命名規則的標題只計數，不印出。
  - 逐項處理。會 `die` 的既有檢查（`as_lookup`、`as_simple_guard`）一律放在
    subshell 裡呼叫，失敗只影響該項。每項結果是 synced、skipped 或 failed 三者
    之一，stderr 印名稱與原因：
    - skipped（依規則不同步）：`keychain-only`、未登記的小寫名稱、
      `as_simple_guard` 拒絕、同一標題出現兩次（兩個都跳過）、sops 已有同名項目
      （沿用 `put` 的「同一個 secret 不放兩個來源」）。
    - failed（出錯）：item id 不符合 `^[a-z0-9]{26}$`、sops 探測回傳 0 與 3 以外的
      值、`op read` 失敗、值為空、超過長度上限或不是單行可列印 ASCII、
      `backend_store put` 失敗、ssh 或遠端 `put` 回傳非 0。
    - 帶 `--push` 時，sops 同名檢查交給遠端的 `put`，本機不檢查。
  - 寫入一定在全部檢查通過之後才做。值以
    `op read --no-newline op://Agent/<item-id>/password` 讀進變數，經 stdin 交給
    寫入目標；值不進 argv、stdout 與 stderr。skipped 與 failed 的項目不碰寫入目標，
    舊值保持不變。
  - 結束時印出三種結果的數量。有任何 failed 就 exit 1，否則 exit 0。
  - 只新增與更新，不刪除 1Password 沒有的項目。
- `put` 保留：`keychain-only` 照舊用它；同步名稱用 `put` 改的值會在下次 `sync` 被
  1Password 的值蓋掉，新值應改在 1Password。
- `secret-guard.sh` 對 `op` 改成預設拒絕：開頭的非選項 word 組成的子指令（一到兩個
  word）不在放行清單就擋。放行
  `--version`、`--help`、`help`、`whoami`、`account list`、`vault list`、
  `completion`。`op --account x ...` 這類帶值的全域旗標會因此被擋，接受這個誤判。
  `op item list` 也擋，因為會把 Personal 的項目標題與網址帶進 context。
- `secret-guard.sh` 也擋 agent 執行 `agent-secret sync`（含 `agent-secret2` 與
  `--push`），跟現有擋 `edit` 的規則寫在同一處；`sync` 只由 Miyago 在自己的終端機跑。
- `run` 的解析順序在三個平台都不變；工作站與 Windows 的 broker 這一輪都不改。

安全審查（security-reviewer，2026-12-02，審的是「執行時用 service account」的原草案；
「同步到 Keychain」是它提出的替代方案）：

| finding | 嚴重度 | 處置 |
| --- | --- | --- |
| F1 service account 每日額度（每帳號 1000 次，`op read` 一次扣 3 次） | high | 採納：改成同步，執行時不呼叫 op |
| F2 `put` 走互動式 op，agent 能叫出 Touch ID | medium | 採納：`put` 不呼叫 op；guard 擋 agent 執行 `agent-secret sync` |
| F3 op 標題比對若不分大小寫，簡易模式可能讀到已登記的值 | high（待測） | 採納：jq 逐字比對兩種命名規則，Keychain 寫入沿用區分大小寫的 account |
| F4 op 沒有文件化的「找不到」exit code，三層 fallback 會在錯誤時落到 sops | medium | 採納：不做三層；`run` 只讀 Keychain，`sync` 出錯就記成 failed |
| F5 `OP_CONNECT_*` 等環境可劫持讀取來源 | medium | 採納：`_op` 清掉 `OP_*`、proxy 變數並固定 `HOME`，有離線測試 |
| F6 service account token 的長度、保管、到期 | medium | 不適用：沒有 service account |
| F7 搬移腳本用 `jq --arg` 會讓值進 argv，`op item create` 會回印項目 | medium | 採納：值經 stdin（`jq -Rs`），丟棄 stdout |
| F8 每次 `run` 多一次網路往返、離線時起不來 | low | 不適用：`run` 不連網 |
| guard 草案的黑名單漏掉 `op run`、`op signin`、`op item share` 等 | high | 採納：改成預設拒絕加放行清單 |

第二輪（security-reviewer，2026-12-02，審的是「工作站自己跑 `op signin`」的版本）：

| finding | 嚴重度 | 處置 |
| --- | --- | --- |
| S1 `op signin` 的 session 會加密存在磁碟、閒置 30 分鐘才失效，UNIX 預設還有快取 daemon | medium | 採納：工作站不登入 1Password；Mac 的 op 呼叫一律帶 `--cache=false` |
| S2 在工作站輸入 master password 拿到的是整個帳號的 session，Personal 也在內 | medium | 採納：Miyago 選擇由 Mac 經 SSH 推送，工作站不碰 1Password |
| S3 op 會從 `XDG_CONFIG_HOME` 找設定檔 | low | 採納：`_op` 也清掉這個變數 |
| S4 `op signin` 輸出的解析細節 | low | 不適用：不在工作站登入 |
| Linux 的 op 路徑比固定 PATH 寬 | low | 不適用：工作站不裝 op |
| 1Password 刪掉的項目會一直留在工作站，Linux 也沒有 `rm` | low | 延後：需要時由 Miyago 手動編輯工作站的 envfile |

沒有未處置的 high 或 medium。

分工：

- security-executor 交付 broker 的 `sync`、guard、離線測試與文件，並寫一支一次性
  搬移腳本，放在 repo 外的 scratchpad。
- Miyago 在自己的終端機跑搬移、sync 與實機驗收，因為這些步驟需要 Touch ID 與
  真實的 op。

搬移腳本的規格：

1. vault `Agent` 不存在就建立。
2. 對 15 個名稱逐一處理：
   - vault 已有同名項目就跳過，所以中斷後可以重跑，不會產生重複標題。
   - 用 `security find-generic-password -w` 讀 Keychain，經 stdin 以 `jq -Rs` 組成
     item JSON，再經 stdin 交給 `op item create --vault Agent -`，丟棄 stdout。
   - 用 `op read` 讀回，在行程內比對，只印 OK、SKIP 或 MISMATCH。

Miyago 的步驟：

1. 跑搬移腳本。
2. 用 `agent-secret edit` 刪掉 sops 裡的 `DEVELOP_MYSQL_PWD`。它目前 Keychain 與
   sops 都有，執行時用的是 Keychain 那一份，sops 那一份已經沒有作用。
3. 跑 `agent-secret sync`，15 個都應該是 synced。
4. 提交並推送步驟 2 改過的 `secrets/agent.enc.yaml`。
5. 工作站 `git pull` dotfile，並確認三件事：`~/.config/agent-secret/aliases.tsv`
   有六個 `sops` tier 的 alias、sops 能解密 `agent.enc.yaml`（`put` 的同名檢查需要
   它），以及 Mac 能用 `~/.ssh/config` 的 Host 名稱免密碼連上工作站。
6. 在 Mac 跑 `agent-secret sync --push <host>`。

取捨：

- 在 1Password 改值後，Mac 要重跑 `sync`、工作站要重跑 `sync --push` 才生效；
  離線、無人看管、MCP 啟動的行為與現在相同。
- 工作站要靠 Mac 推送，Mac 不在或連不上時無法更新工作站的值。
- `allowed_commands` 照舊由 broker 執行，沒有損失。
- 1Password 的 15 個值會同步到 1Password 雲端；production 項目不在其中。
- 工作站 envfile 已有的同名 key 會被 1Password 的值蓋掉，不在 vault 裡的 key 不動。
  15 個值會以明文存在工作站的 envfile（mode 600），與現行 envfile 的做法相同。

驗收分兩組。

離線驗收由 security-executor 完成，再交給 fresh verifier 複驗：

1. guard 在 Claude hook、shared adapter、OpenCode 三組測試都通過。
   - 快速排除（`secret-guard.sh` 開頭的字面比對）要納入獨立的 word `op`。
   - 擋下：`op read`、`/opt/homebrew/bin/op run -- env`、`command op item list`、
     `op --account x item get y`、`op inject`、`op signin`、`op vault get x`、
     `op account get`、`agent-secret sync`、`agent-secret2 sync --push h`。
   - 放行：`op whoami`、`op vault list`、`op account list`、`op --version`、
     `sops --version`、`open .`、`echo "op read"`、`agent-secret run X -- true`。
2. `test_agent_secret.sh` 用 fake `op` binary（記錄 argv 與環境）涵蓋：
   - 寫入、各種 skipped、各種 failed，以及開頭三項檢查失敗時中止、什麼都不寫。
   - 呼叫端設了 `OP_SERVICE_ACCOUNT_TOKEN`、`OP_CONNECT_HOST`、`HTTPS_PROXY` 時，
     fake op 看不到這些變數。
   - 值不出現在 fake op 與 Keychain 寫入的 argv，也不出現在 stdout 與 stderr。
   - `op read` 失敗、值超長兩種情境下，對應的 Keychain 舊值不變（用檔案模擬的
     Keychain）。
   - 有 failed 時 exit 1，只有 skipped 時 exit 0；Linux 與 Windows 拒絕 `sync`。
   - fake op 看不到呼叫端的 `XDG_CONFIG_HOME`，每次呼叫的 argv 都有 `--cache=false`。
   - `--push`（fake ssh 記錄 argv 與 stdin）：
     - 值只出現在 ssh 的 stdin，不出現在 ssh 的 argv、stdout 與 stderr；本機
       Keychain 沒有被寫入。
     - `-oProxyCommand=x`、`user@host`、空字串這類 host 被拒絕，什麼都不寫。
     - 連線檢查失敗時中止、不呼叫 op；單一項目的 ssh 回傳非 0 時記成 failed、
       其他項目照常處理，最後 exit 1。
3. pre-commit 的測試全過。

實機驗收由 Miyago 執行：

1. 搬移腳本 15 個名稱都印 OK；中斷後重跑，vault 內每個名稱仍只有一個項目。
2. `agent-secret sync` 印出 15 個 synced、0 個 failed。
3. 在 `Agent` 建一個值不敏感的 `SYNC_TEST_DUMMY` 再 `sync`，然後執行
   `agent-secret run SYNC_TEST_DUMMY -- sh -c 'test "$SYNC_TEST_DUMMY" = <預期值>'`，
   應回傳 0；改值再 `sync` 後，同樣檢查新值。`sync` 由 Miyago 跑，`run` 的檢查指令
   可以由 agent 代跑。
4. 測完刪掉 1Password 的 `SYNC_TEST_DUMMY`，並執行 `agent-secret rm SYNC_TEST_DUMMY`；
   之後 `agent-secret list` 不再出現這個名稱。這一步要在推送工作站之前做完，因為
   Linux 不支援 `rm`。
5. 在 Mac 跑 `agent-secret sync --push <host>`，印出 15 個 synced、0 個 failed；
   接著在工作站執行
   `agent-secret run HACKMD_TOKEN -- sh -c 'test -n "$HACKMD_TOKEN"'`，應回傳 0。
   `sync --push` 由 Miyago 跑，`run` 的檢查可以由 agent 經 ssh 代跑。

### 2026-10-05 搬移紀錄

從舊 KeePassXC broker 搬到新 broker 的 6 個 alias（名稱與環境變數名稱沿用）：

| alias | tier |
| --- | --- |
| `gitlab-aluo` | `sops` |
| `gitlab-dunqian` | `sops` |
| `cloudflare-dunqian-itrd` | `sops` |
| `github-personal`（只允許 `/opt/homebrew/bin/gh`） | `sops` |
| `typesafe-api` | `sops` |
| `production-gcp-openvpn` | `keychain-only` |

另有 `claude-eval`（`keychain-only`）與 `redmine` 登記在新 broker，不屬於這次搬移。

驗證方式：在不顯示值的前提下比對新舊兩邊的值。

- 4 個比對相同。
- `github-personal` 以功能性檢查確認可用。
- `production-gcp-openvpn` 已於 2026-10-05 比對相同。原本以為這一項要等 Miyago
  按 Keychain 的確認，實際上 `keychain-only` 的讀取不會跳確認視窗（見「尚未處理」）。
- KeePassXC 的資料與舊腳本在觀察期內保留，不刪除。

### 其他 runtime 的 secret 邊界（2026-10-06）

Claude 的邊界是 `settings.json` 的 `Read(...)` deny 加 `secret-guard.sh`。這一節把等效
保護延伸到其他 runtime。判斷規則只有 `config/ai/claude/hooks/secret-guard.sh` 一份；
`config/ai/shared/hooks/secret-guard-adapter.sh` 只轉換各 host 的輸入輸出格式。威脅模型
不變：防合作型 agent 的意外外洩，缺 `jq`、格式不符時 fail-open，不是硬邊界。

| runtime | 指令（secret guard） | 檔案路徑 deny | 生效方式 |
| --- | --- | --- | --- |
| Codex | `setup_codex.sh` 把 `secret-guard.sh` 註冊到 `PreToolUse`（matcher `Bash`） | 未做，另案 | 跑 `setup_codex.sh` 後 |
| OpenCode | `plugins/secret-guard.js` 在 `tool.execute.before` 經 adapter 呼叫 guard，命中就 throw | `opencode.json` 的 `permission.read` | `~/.config/opencode` 是 symlink，下次啟動 |
| agy | `hooks.json` 的 `secret-guard` 區塊（`PreToolUse`，matcher `run_command\|read_file`）經 adapter；agy 另有分級：讀憑證 `force_ask`、不可逆操作 deny（見 adapter header） | `antigravity-cli/settings.json` 的 `write_file` deny；憑證 `read_file` 放 ask，交給 hook 的 `force_ask` | hooks 是 symlink，立即；settings 要跑 `setup_gemini.sh` |
| Grok | 未做 | 未做 | -- |

有官方文件支持的部分：

- Codex：`PreToolUse` 的輸入是 `tool_input.command`（字串）與 `cwd`，deny 的輸出是
  `hookSpecificOutput.permissionDecision`，與 Claude 相同，所以直接掛 `secret-guard.sh`、
  不經 adapter。文件載明 `ask` 尚未支援，guard 本來就只回 deny。
- OpenCode：`permission` 規則是最後一條命中的生效，pattern 開頭的 `~` 會展開；`read` 的
  內建預設（`*.env`、`*.env.*` deny，`*.env.example` allow）在自訂 `read` 時重列。
  plugin 在 `tool.execute.before` throw Error 可以擋下工具呼叫。

需要實測的部分（都要啟動該 runtime，離線測試驗不到）：

- OpenCode：`output.args` 裡 bash 指令的鍵名文件沒寫，plugin 依序試 `command`、`cmd`、
  `script`，讀不到就放行；`read` 規則比對的是絕對路徑還是相對路徑、`*` 是否跨 `/`，
  文件也沒有明講。
- agy：`run_command` 的參數鍵名（adapter 試 `CommandLine` 等常見寫法）、matcher
  `run_command` 是否命中、`{"decision":"deny"}` 是否真的擋下，以及 `settings.json` 的
  deny 對目錄底下的檔案是否生效，都沒有文件可查。`.env` 的 glob 寫法沒有記載，沒有加。
- Codex：註冊邏輯只以暫存目錄離線驗證，live 的 `~/.codex/hooks.json` 要跑安裝流程才會有。

已知缺口：

- Codex 沒有檔案路徑的 deny。要靠 permission profile 遷移，牽涉 `sandbox_mode` 與
  `approval_policy`，另案處理。
- `secret-guard.sh` 只看 CLI 子指令，不看 `cat`、`head`、`grep` 讀檔。Gemini 的
  `policies/custom-rules.toml` 自動 allow 這幾個指令，經 shell 讀受保護路徑的檔案不會被擋。
- Grok 未做：它把 `HOME` 換成假目錄（guard 以 `$HOME` 解析 `~/dotfile/secrets`）、
  `config.toml` 的管理者不明，而且尚未登入，無法驗證。

測試：`config/ai/shared/hooks/tests/`（adapter 與 Codex 註冊）、
`config/opencode/tests/secret-guard.test.js`（`bun test`）。

### 尚未處理

- `keychain-only` 沒有讀取確認。2026-10-05 實測：`claude-eval` 與
  `production-gcp-openvpn`（都經 broker 的 `put` 以 `-T ""` 建立）在無人看管下被
  `agent-secret run` 讀取四次，全部成功，沒有跳任何 macOS 確認視窗。推測原因（未驗證）：
  項目由 `/usr/bin/security` 建立、也由它讀取，被視為建立者自己存取。原 Plan 的 F6
  處置（以 `-T ""` 區分 broker 與 agent）因此實測無效；Miyago 當日選擇接受現狀並把
  文件改對。目前唯一的讀取限制是 `allowed_commands` 列出的絕對路徑。
- `config/zsh/.zshrc.d/secrets.zsh` 在 shell 啟動時自動 source `~/.env.secrets`，
  與本 spec「Shell 載入」的規定（不要無條件 source 全部 secret）衝突。
- age 私鑰仍是 `~/.age/key.txt` 明文檔；改由 Keychain 提供尚未做。
- 寫快取 `~/.env.secrets` 時沒有跳脫值（`sec reload` 直接輸出 `export K="值"`）：
  值含 `"`、`$` 或反引號時，source 會執行或截斷內容。
- `agent-secret` 的殘餘風險：被允許的指令會繼承呼叫端的環境，包含 `export -f`
  匯出的函式與直譯器的啟動變數。實測：allowlist 內的指令如果是 bash 腳本，呼叫端
  匯出的 `printf` 函式會在那個腳本裡執行，並記到注入的值；`NODE_OPTIONS`、
  `PYTHONSTARTUP` 這類變數同理（推論，未實測）。Broker 本身不受影響（`-p` 不匯入
  函式），但 `allowed_commands` 限制的是「執行哪個程式」，不是「那個程式在什麼環境
  下跑」。這屬於主動規避，超出目前的威脅模型（合作型 agent 的意外外洩），broker
  不為此清理子行程的環境。

## Phase 計畫

### Phase 1: 基礎建設

- 安裝腳本（age + sops）
- 初始化 age key pair
- 建立 `secrets/` 目錄和 `.sops.yaml`
- `.gitignore` 更新

### Phase 2: Shell 整合

- `secrets.zsh` 載入模組
- 解密快取機制
- `sec reload` / `sec edit` command workflow

### Phase 3: Setup 整合

- `setup.sh` / `setup.ps1` 整合安裝流程
- 首次 setup 引導建立或匯入 age key
- 換機器的 onboarding 體驗

## Risks

| 風險 | 影響 | 緩解 |
| --- | --- | --- |
| age key 遺失 | 所有 secret 無法解密 | key 備份到 macOS Keychain 或實體 USB |
| 不小心 commit 解密後的檔案 | secret 外洩 | `.gitignore` + git hook 檢查 |
| sops 版本升級改格式 | 無法解密舊檔案 | pin sops 版本，定期驗證 |
