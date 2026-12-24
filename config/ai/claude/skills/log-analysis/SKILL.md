---
name: log-analysis
description: "Log analysis methodology；觸發詞：shared logs、error logs、debugging production、log digging。系統性提取 patterns，分開 signal 與 noise。"
alwaysApply: false
when_to_use: "分析 error logs、production logs、stack traces，或從 logs 定位 root cause 時。"
tags: [logs, incident, production, root-cause, debugging, sre]
shell: required
runtime-scope: claude-native
---

# 日誌分析方法論

分析日誌時用結構化方法，不要一次 dump 整個 log，不要看到第一個 error 就下結論。

## 觸發條件

- 使用者分享 log 片段或要求分析日誌
- 使用者提到「看 log」「查 log」「debug production」
- 需要從日誌中定位問題根因

## 分析流程（每步有判定 + 分流）

```text
Step 1: 確定時間範圍 -> 輸出 TIME_RANGE + SOURCE
Step 2: 確認取得方式 -> 輸出 LOG_CMD（涵蓋完整時間範圍）
Step 3: 統計 signal  -> 輸出 TOP_PATTERNS + ERROR_COUNT
  |- 連線類 pattern -> 切 health-check（帶 service name）
  |- 資源類 pattern -> 本地處理（docker stats / df -h）
  |- 應用邏輯 pattern -> Step 4
Step 4: 追蹤因果鏈   -> 輸出 ROOT_CAUSE + CAUSAL_CHAIN
Step 5: 比對基線     -> 輸出 SEVERITY（突發 vs 慢性）
  v
回報 -> 建議下一步：
  |- 已修復 -> /post-mortem
  |- 需要改 code -> 帶著 ROOT_CAUSE 回到開發流程
  |- 需要改 infra -> 帶著 CAUSAL_CHAIN 切 docker-k8s 或 health-check
```

### 1. 確定時間範圍 -> 輸出 `TIME_RANGE` + `SOURCE`

從 context 推斷或問使用者：

- 事件發生的大概時間
- 正常運作的最後已知時間
- 時區（預設 UTC+8）

**從 health-check / docker-k8s 進來時**：`TIME_RANGE` 和 `SOURCE`（container/service name）已確定，跳到 Step 2。

### 2. 確認取得方式 -> 輸出 `LOG_CMD`（涵蓋完整 `TIME_RANGE`）

依來源選一個 `logs` 函式當 `LOG_CMD`，參數是起訖時間。後續統計都直接 pipe 它，不先截斷。
每次 Bash 呼叫都是新的 shell，函式定義與變數要和使用它的 pipeline 寫在同一次呼叫。

```bash
# Docker（時間用 RFC3339，例如 2026-01-02T03:00:00Z）
logs() { docker logs --timestamps --since "$1" --until "$2" "$SOURCE" 2>&1; }

# journalctl（時間用 "YYYY-MM-DD HH:MM:SS"）
logs() { journalctl -u "$SOURCE" --since "$1" --until "$2" -o short-iso --no-pager; }

# K8s pod：沒有 --until，用 --timestamps 截掉結束時間之後的行；時間用 UTC 的 RFC3339（結尾 Z）
logs() { kubectl logs "$POD" -n "$NS" --timestamps --since-time="$1" --tail=-1 | awk -v end="$2" '$1 <= end'; }
# 只看最近一段時間時改用相對範圍
kubectl logs "$POD" -n "$NS" --timestamps --since=30m --tail=-1 | grep -ciE "error|fatal|panic|exception|critical"

# 確認有內容，並看第一行時間是否接近起點（輪替會讓較早的 log 消失）
logs "$TIME_START" "$TIME_END" | wc -l
logs "$TIME_START" "$TIME_END" | head -1
```

**判定：有沒有拿到 log？**
- 空的 -> 容器可能已重啟（K8s 加 `--previous`；Docker 重建過的容器要從集中式 log 找）
- 起點之前的 log 已輪替 -> 改查集中式 log，或在回報寫明實際涵蓋範圍
- 權限不足 -> 提示使用者需要的權限
- 有內容 -> 帶 `LOG_CMD` 進 Step 3

只有要反覆查同一段 log 時，才把 `logs` 的完整輸出存到 scratchpad 再查那個檔，分析完就刪除。

### 3. 統計 signal -> 輸出 `TOP_PATTERNS` + `ERROR_COUNT`

在來源端對完整時間範圍統計，只把統計結果讀進對話。

```bash
ERR='error|fatal|panic|exception|critical'

# 錯誤計數：先看全貌
logs "$TIME_START" "$TIME_END" | grep -ciE "$ERR"

# 錯誤分類：哪類錯最多（去掉行首時間戳，數字正規化）
logs "$TIME_START" "$TIME_END" | grep -iE "$ERR" | sed -E 's/^[^ ]+ //; s/[0-9]+/#/g' | sort | uniq -c | sort -rn | head -10

# 時間分布：突然爆發還是持續發生（每分鐘；範圍很長時把 16 改成 13，變成每小時）
logs "$TIME_START" "$TIME_END" | grep -iE "$ERR" | cut -c1-16 | sort | uniq -c
```

**分流（根據 TOP_PATTERNS 分類）：**

| Pattern 類型 | 範例 | 分流到 |
|-------------|------|--------|
| 連線類 | `ECONNREFUSED`, `ETIMEDOUT`, `MongoNetworkError` | 切 `health-check` Step 1（帶目標 host:port） |
| 資源類 | `ENOMEM`, `OOMKilled`, `ENOSPC`, `EMFILE` | 本地處理：`docker stats` / `df -h` / 調 limits |
| 應用邏輯類 | `TypeError`, `ValidationError`, stack trace | 進 Step 4 追因果鏈 |
| 認證類 | `401`, `403`, `AuthenticationError` | 檢查 token/secret 設定 |
| 無明顯 error | 錯誤數 = 0 | 擴大時間範圍重試，或查 system log（`dmesg`, `journalctl -k`） |

### 4. 追蹤因果鏈 -> 輸出 `ROOT_CAUSE` + `CAUSAL_CHAIN`

```bash
# 取 top pattern 最早出現處的前後文（行數上限只限制讀進對話的內容）
logs "$TIME_START" "$TIME_END" | grep -F -B5 -A5 "{top-pattern 的原文片段}" | head -50

# 追蹤特定 request ID / trace ID
logs "$TIME_START" "$TIME_END" | grep -F "{request-id}" | head -100
```

**判定：能不能建立因果鏈？**
- 能 -> `CAUSAL_CHAIN = A -> B -> C`，`ROOT_CAUSE = C`
- 不能（log 資訊不夠）-> 需要更多 log source：
  - 同一 namespace 的其他 pod？（`kubectl logs` 其他 container）
  - 上游服務的 log？（用 `ECONNREFUSED` 的目標 host 找對應 container）
  - system log？（`dmesg | tail -20`）
  - 需要同時撈多個獨立 log source（多個 pod／上游服務／system log）時，用並行 Agent 一次抓齊，不要逐個串行

### 5. 比對基線 -> 輸出 `SEVERITY`

基線與異常時段用同一個來源、同一組 `ERR` 與相同長度的時間範圍，再比較計數。
基線優先取前一天或前一週的同一時段，避開流量差異。

```bash
# 正常時段：BASELINE_END - BASELINE_START 要等於 TIME_END - TIME_START
logs "$BASELINE_START" "$BASELINE_END" | grep -ciE "$ERR"

# 異常時段：即 Step 3 的 ERROR_COUNT
logs "$TIME_START" "$TIME_END" | grep -ciE "$ERR"
```

**判定：**
- 異常時段 >> 正常時段 -> `SEVERITY=突發`（可能跟 deploy/config change 有關）
- 一直都有 -> `SEVERITY=慢性`（tech debt / 需要長期修復）
- 基線時段沒有 log（已輪替或服務未上線）-> 跳過，回報寫明沒有基線

## 回報格式 + 下一步

```text
[Log Analysis] {service-name} | {TIME_RANGE}

問題：{一句話描述}
錯誤數量：{ERROR_COUNT} errors in {duration}
Top Pattern：{TOP_PATTERNS[0]}
因果鏈：{CAUSAL_CHAIN}
嚴重度：{SEVERITY}
根因：{ROOT_CAUSE}

下一步：
  -> {具體行動，帶入對應 skill 和變數}
```

**回報後的分流：**
- 問題已修復 -> 建議 `/post-mortem`（帶入 ROOT_CAUSE + CAUSAL_CHAIN + TIME_RANGE）
- 需要改 code -> 帶 ROOT_CAUSE 回開發流程（使用者決定）
- 需要改 infra -> 切 `docker-k8s`（K8s 問題）或 `health-check`（連線問題），帶入已確認的變數
- 需要看更多 log -> 回 Step 2 換 SOURCE

## 與其他 SRE skill 的銜接

- 從 `health-check` 進來時：`TIME_RANGE` + `SOURCE` 已確定，跳到 Step 2
- 從 `docker-k8s` 進來時：`NS` + `POD` 已確定，轉為 `SOURCE`，跳到 Step 2
- 從 `issue-ops` Stage 4a 進來時：`BRANCH` + run ID + failed job 已確定，`TIME_RANGE` = CI run 時間，跳到 Step 2
- 分流到 `health-check` 時：帶入從 log 中提取的目標 host:port
- 結束後到 `/post-mortem`：帶入 ROOT_CAUSE + CAUSAL_CHAIN + TIME_RANGE

## 規則

1. 先在來源端對完整時間範圍統計，再細看個案；單次讀進對話的內容不超過 200 行，這個上限不套用在統計的輸入，也不拿 `tail` 的結果當樣本
2. 先看 pattern（`sort | uniq -c`）再看個案
3. 不要看到第一個 error 就下結論 -- 它可能是結果不是原因
4. 區分 application log 和 system log -- 問題可能在不同層
5. 時間戳很重要 -- 沒有時間的 log 分析是猜測
