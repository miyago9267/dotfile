# rule-enforcement：讓每條規則都有執行者

來源：Lauren Tan 方法整理〈讓 AI 值得放手〉（cablate.com，2026-11-18），第 2.4、2.6 章與第 4 章規則 1、2、4、11、12。

## 現況差距（2026-12-11 實測）

| PDF 要求 | 現況 | 差距 |
|---|---|---|
| 規則表：每條規則記下靠甚麼強制（2.4、規則 2 驗收） | 常駐文字 4 份共 153 條規則（AGENTS.md 50、claude/AGENTS.md 31、MEMORY.md 23、PROFILE.md 49），約 26 KB，沒有對照表 | 說不出哪條有執行者、哪條只是文字 |
| 新檢查要先在真實錯誤上失敗過（規則 2 紀律 1） | 11 份 hook 測試全綠，pre-commit 在 hook 路徑變更時會跑 | 沒有證明把 guard 換成空殼時測試會變紅 |
| 糾正往最強層放，文字只留給判斷題（規則 2） | 24 個註冊 hook 中，persona、subagent-stop、task-completed、post-compact 等是注入文字的提醒；goal-handoff-guard、zh-tw-guard 用 regex 判讀散文 | 提醒型 hook 其實是第 4 層；散文 regex 屬語義判斷 |
| 完成要附證據，而且驗最後版本（規則 4、11） | 「完成 gate」只寫在文字裡 | 沒有機器檢查「最後一次改檔之後有跑驗證」 |
| 停止清單要有硬擋（2.6：部署、刪資料、force push、對外發訊） | destructive-guard、ops-write-guard 用 `ask`；bypass 模式下 `ask` 不生效（2026-09-24 實測，當時決定維持 ask） | 在 bypass 下等於沒有機器擋 |
| 破例要寫理由、到期日、核准人，不開全域放行（2.4） | `DOTFILE_SKIP_TESTS=1`、`#direct` 是不帶理由與期限的全域放行 | 破例無法稽核 |

## 方案

### Phase 1：稽核機制（不改執行期行為）

1. `config/ai/rules/registry.json`：4 份常駐文字的每條規則一筆，欄位為 `id`、`file`、`text_sha`（正規化後的 bullet 文字雜湊）、`layer`（`structure` / `block` / `test` / `judgment` / `reminder`）、`enforcer`、`test`、`origin`。
2. `script/common/rules_audit.py`（只用 stdlib），由 pre-commit 在 `config/ai/**` 有變更時執行，違規即擋，錯誤訊息直接寫怎麼修：
   - 常駐文字裡有 bullet 不在 registry，或 registry 有失效的 `text_sha`。
   - `layer` 為 `block` / `test` 的規則：`enforcer` 檔案存在、被 `settings.json` 或 `pre-bash.sh` 引用、`test` 檔案存在。
   - `settings.json` 註冊的每個 hook 都要出現在 registry；`block` 類 hook 必須有測試。
   - 行內破例 `rule-exception: <id> reason=<…> expires=<YYYY-MM-DD> approver=<…>` 欄位齊全且未過期。
   - 常駐文字總位元組數不得超過 `registry.json` 裡的 `text_budget_bytes`（只降不升的棘輪）。
3. `script/common/mutation_gate.sh`：對每個 `block` 類 hook，用空殼（`exit 0`）取代後跑它的測試，測試必須失敗；hook 路徑變更時由 pre-commit 執行。

### Phase 2：新增硬擋（只做有證據的）

4. `completion-evidence-guard.py`（Stop hook）：只看 transcript 結構，不解析散文。本回合最後一次改檔（Edit / Write / MultiEdit / NotebookEdit，或可寫入的 Agent）晚於最後一次驗證類動作（registry 定義的指令 allowlist，或 `verifier` Agent）時，exit 2 並說明要補跑哪一類驗證。只改 `.md` / `.txt` 的回合放行。
5. 停止清單改 `deny`（2026-12-11 Miyago 決定，取代 2026-09-24 的全面 ask）：force push、刪遠端 branch/tag、production 部署改 `deny`；其他 destructive 動作維持 `ask`。`SRE_GUARD_BYPASS` 對 production 部署不再生效，也不開 CI 例外（2026-12-11：以當天決定為準；repo 內沒有流程依賴它）。
6. `DOTFILE_SKIP_TESTS` 改成必填理由（`DOTFILE_SKIP_TESTS="<理由>"`），寫入 `.ai/skip-log`。

### Phase 3：補缺口（2026-12-11）

7. Bash 改檔：`bash-write-tracker.py` 比對每次 Bash 前後的 git 工作區內容雜湊，不解析指令字串；失敗的指令（PostToolUseFailure）同樣記錄，但不產生驗證收據；同一時間窗內其他 agent 寫過的路徑不歸給這次 Bash。限制：只看 Bash 當下 cwd 所在的 repo。
8. 假驗證（`echo pytest`）不補：字面比對無法確認測試真的執行，換一支假腳本就能繞過。
9. skip-log 理由的所有控制字元換成空白。
10. 提交競態：pre-push 以 `rules_audit.py --rev <sha>` 稽核被推送的 commit；post-commit 比對 pre-commit 記下的 tree，不一致時警告。

## 驗收

- Phase 1：在乾淨工作區跑 `rules_audit.py` 通過；故意加一條未登記 bullet、刪掉某 block hook 的測試、放一個過期破例，各自讓它失敗。`mutation_gate.sh` 對現有每個 block hook 都回報「空殼時測試變紅」。
- Phase 2：completion-evidence-guard 的測試含紅案例（改 `.sh` 後未驗證即停 → exit 2）與綠案例（改後跑測試、只改 `.md`、stop_hook_active）。
