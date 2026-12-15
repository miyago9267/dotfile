---
name: today
description: >-
  整理站立會議或週會報告：回溯最近幾個工作天在 ITRD 做的工作，依類別整理，
  延續既有議題產出今日待辦。觸發：站立會議、standup、站會、早會報告、週報、週會、
  上週、我昨天做了什麼、今天要報什麼、/today
when_to_use: "Miyago 要準備站立會議或週會報告，或想回顧最近幾個工作天的 ITRD 工作並排今日待辦時。"
tags: [today, standup, sre, itrd, daily, report]
effort: low
shell: required
runtime-scope: shared-core
user-invocable: true
---

# today

把最近幾個工作天的 ITRD 工作證據，整理成一份能直接念的站會或週會報告。
範圍只含 ITRD 工程事項：基建類（Infra、Security、Perf、Fixing、Billing）與專案類（PMS、NEW_PMS、DQOP、dq-line、RMS 等）。個人 side project、forks、AI 工具不算。

## 參數

- `/today`：回溯 3 個工作天（週一自動跨週末）
- `/today 5`：回溯 5 個工作天
- `/today 週報`，或口頭說「週報」「週會」「上週」：週報模式，範圍是上一個週一到週五，以實際日曆計算。例如今天是週一 11/16，範圍就是 11/09(一)–11/13(五)。
- Miyago 口頭補充的事（會議、支援、口頭需求）直接併入，不必有 commit

## 流程

1. 收證據（read-only）：

   ```bash
   python3 ~/.claude/skills/today/scripts/collect.py --day <上一個工作天>   # 日報的「昨天做的」
   python3 ~/.claude/skills/today/scripts/collect.py --days 3             # 今天要做的、延續判斷
   ```

   週報模式時，取足以涵蓋上週一的天數，再自行依日期過濾到上週一至週五。

   來源是 ITRD / DevOps / vigil / itrd-kb / sre-kb 的 git commits（所有 branch、author
   含 `miyago`）、sre-kb 每日 journal、ITRD auto memory（其他 session 寫下的調查結論），以及
   每個 Claude session 的第一則提問與所有「結果：」回覆。session 沒有 commit 時，代表調查、排查、
   支援類工作，一樣算進去。腳本輸出的 counts 為 0 的來源要說出來，不要當成沒做事。

   `~/Project/Active/ITRD/.ai/TODO.md` 與上一份報告**不是證據**：它們只能用來對照狀態與預計日期，
   不能讓任何一條進入報告。

2. 事實查核（印出報告前必做，未完成前不輸出任何草稿）：

   - 先在內部列一張查核表，每條候選項目一列：`項目 | 證據（commit 訊息、journal 標題、session id、memory 檔名）| 證據日期 | live 核對結果`。證據欄空白的列直接刪掉；只來自 TODO 或上一份報告的列一律刪掉。
   - 「昨天做的」只收證據日期等於上一個工作天的列；日期以證據上的時間為準，不用 TODO 或記憶推測。
   - 每條「已完成」至少要有一項 live 核對或已合併的 commit。MR 用 GitLab MCP 查 state；session 自稱完成但 MR 仍 opened 的，寫成待合併，不寫已完成。
   - live 查不到（憑證過期、權限不足）時，該列在依據行標「未經 live 核對」，不偷偷當成已驗證。
   - 查核表不印出來，只印最後報告；Miyago 追問某條時再引用該列證據。

   - 先找上一份報告當基準：跑 `python3 ~/.claude/skills/today/scripts/collect.py --last-report`，取 Miyago 自己貼出的最近一份報告。assistant 產出的草稿不算基準：Miyago 貼出時刪掉的項目視為已放棄，不要再加回來。
   - 延續要有近期活動：上一份報告或 TODO 裡未完成的項目，只有在證據範圍內（日報為最近 3 個工作天，週報為該週）有 commit、journal、session 或 live 狀態變化時才列進報告，並依新證據更新狀態。沒有近期活動的不列進報告，改在報告後用一行「長期未動，要保留嗎：…」列出（最多 5 項），由 Miyago 決定。
   - 新事一條都不能漏：證據裡每一組 commit、每個 journal 標題、每個有結果的 session，都要對應到報告的一條，或在依據行說明排除的原因（太技術、個人專案）。報告寫完後先對一次這個覆蓋。
   - 狀態判定依序參考：當期證據（commit、journal、session、memory）→ live 狀態 → `TODO.md` → 上一份報告；後兩者只補預計日期，不補項目。
   - live 狀態只用唯讀查詢，例如 GitLab MCP 查 MR／issue 狀態、`argocd app list`、`kubectl get`、`gcloud ... list/describe`、`dig`，以及 repo 裡的實際設定（例如 appset 還有沒有 testing 元素）。
   - 「已完成」必須有 commit、MR 已合併或 live 狀態佐證；「預計日期」必須有出處（Miyago 的上一份報告、TODO、issue），沒有出處就用「（調查中）」，不自己推日期。
   - TODO 和 live 狀態衝突時，以 live 為準，報告照 live 寫，並把差異放進「更新 TODO.md」的提議。
   - 上一份報告的日期或星期寫錯（例如 11/24 標成週三），照實際日曆改正。
   - 查不到任何證據的項目不列進報告，改在報告後的依據行排除並附原因。

3. 歸納成「類別 + 子類」清單：
   - 類別依固定順序排列：1. Infra 2. Security 3. Perf 4. Fixing 5. Billing 6. Project 7. Other。沒有項目的類別整段省略，編號依實際出現的類別連續編。
   - 類別看這件事「為了什麼」：Infra 是基建變動（退役、搬遷、IaC、DB 升級）；Security 是資安事件與因應；Perf 是系統與工具升級、效能改善（例如 Redmine、GitLab 升級）；Fixing 是修壞掉的東西；Billing 是成本；Project 是各專案或服務的需求。
   - 每條格式為 `- [子類] 描述（狀態）`。子類寫這件事的性質，例如 [退役] [升級] [IaC] [Forensics] [搬遷] [監控] [帳單]；也可以直接用另一個類別名表示性質，例如 Security 底下因資安引起的修復寫 [Fixing]、Fixing 底下的基建問題寫 [Infra]。Project 類的子類用專案或服務名，例如 [PMS]、[DQOP]、[通報機器人]。
   - 描述只寫一小句白話（約 20 字內），讓 PM 聽得懂做了什麼，不寫起因、MR 編號與技術細節。

   - 太技術、PM 聽不懂的項目不列，例如 CI 內部機制、設定檔重整、資源參數微調、drift 同步、secret 稽核。
   - 狀態用全形括號，只能是以下五種：`（MM/DD(週X)已完成）`、`（預計MM/DD(週X)）`、`（等待PM規劃）`、`（暫緩）`、`（調查中）`；跨多天完成可寫 `（MM/DD(週X)~MM/DD(週X)）`。
   - 週X 用實際日曆算，不憑印象寫。
   - 已完成與進行中、規劃中的項目放在同一個清單，不另開「今日待辦」區塊（週報格式）。
   - 有子項目時，父項目標整體狀態，子項目只在狀態不同時才標；子項目可以只列名稱（例如要升級的 DB 清單）。
   - 同一議題的多個 commit 合成一條，寫成做了什麼事，不逐條抄 commit message。
   - 只寫有證據的事。session 只有提問、看不出結果的，標「（調查中）」而不是「（MM/DD(週X)已完成）」。
   - revert、暫緩、drift 同步這類事要保留，站會上常被追問。
   - 日報模式：只分「昨天做的」與「今天要做的」兩段。「昨天做的」只放上一個工作天（週一指上週五）有動作的項目，依類別分組並標狀態，更早完成的不列；進行中、等人的項目寫進「今天要做的」。
   - 週報模式：超出範圍的已完成項目不列；未完成項目依第 2 步「近期活動」規則取捨，留下的帶上有出處的「預計MM/DD(週X)」。

4. 延續出「今天要做的」3-5 條（僅日報；週報沒有此區塊）。從上一步的議題往下接，每條前面標類別，例如 `[Infra]`。常見延續方向：
   - 做到一半的 → 繼續 / 收尾（開 MR、補 review 回覆、merge 後觀察）
   - 剛上線或改設定的 → 觀察 metrics / alert / log，確認沒有副作用
   - 調查類 → 產出結論、發 issue、或提優化方案
   - IaC / 權限 / 成本 → drift 檢查、盤點、降規、補文件
   - 其他人等你的 → 同步或交接

   待辦要具體到能說出對象（哪個服務、哪個 repo、哪個 alert），不寫「持續優化系統」這種空話；
   可以合理推測，但每條都要能對回某個近期議題。

5. 報告完成後提議更新 `TODO.md`：把證據顯示已完成的項目移到「最近完成」，新議題補進對應區塊，TODO 與 live 狀態的差異也一併列出。
   這是本 skill 唯一允許的寫入，Miyago 同意後才改。

6. 週報才有「阻塞 / 需協助」：列卡住、等人、需要協作的，沒有就寫「無」。日報沒有這段，等人的事寫成「今天要做的」其中一條（例如「等 RD 合併 X」）。日報後面的依據行與「長期未動」提醒照舊附在報告外。

## 輸出格式

直接給能貼到群組或照念的內容，台灣繁體中文、口語但專業，不加 emoji。第一行只寫報告人姓名（沿用 Miyago 上次給的報告，沒有就寫「（姓名）」讓他自己填），不加日期標題。日報只有兩段：

```markdown
（姓名）
**昨天做的（12/14(一)）**
1. Infra：
   - [資料同步] PMS 鏡像庫 10 張表全部同步完成（12/14(一)已完成）
2. Project：
   - [DQOP] 圖片 bucket 改成每個專案各一個（12/14(一)已完成）

**今天要做的**
1. [Infra] 合併鏡像空值修正
2. [Perf] 整理 PMS 呼叫會員中心加快取的方案
```

週報範例如下：

```markdown
（姓名）
1. Infra：
   - [退役] dq-line、n8n、chromadb、crawler3、7、8（11/02(一)已完成）
   - [升級] MySQL 資料庫升級 8.4（等待PM規劃）
     - pms-new 及 pms-new-replica
     - pms-stage、production-db3、rms-master-1 皆已完成（11/02(一)~11/05(四)）
2. Security：
   - [Forensics] 攻擊 log 分析（預計11/09(一)）
   - [Fixing] 修復服務監控一直誤報（11/09(一)已完成）
3. Perf：
   - [升級] GitLab 升級，17.5.3 -> 19.5.3（11/07(六)已完成）
4. Fixing：
   - [Infra] 修復 log 無法正常儲存（11/12(四)已完成）
5. Project：
   - [通報機器人] 上線新版問卷（預計11/11(三)）

**阻塞 / 需協助**
- 無
```

報告後附一行「依據：N 個 commits、J 篇 journal、M 則 session、K 項 live 核對」；再用一兩句說明這次求證後和上一份報告或 TODO 不一樣的地方（例如 MR 其實已合併、預計日期已趕不上）。查不到證據而排除的項目列一行，附上原因。

## 邊界

- 只讀：不 commit、不發訊息、不改 issue、不寫知識庫；求證用的 live 查詢都必須是唯讀指令。唯一例外是 Miyago 同意後更新 `TODO.md`。
- 證據不足（腳本輸出 `not enough data`）就直接說，請 Miyago 口頭補充，不自己編完成事項。
- 待辦可以「掰」，完成事項不行。
- 不把 credential、個資、客戶資料抄進報告；人名權限類變更寫「調整 IAM 權限」即可。
