---
spec: hook-strict-evolution
batch: 1
created: 2026-12-15
---

# Tasks: Hook 嚴格化

> Spec: `docs/specs/hook-strict-evolution/SPEC.md`
> Batch: 1（Phase A）

## 前置條件

- [x] 確認 spec 範圍（Phase A：R1 到 R6，加 R9、R10、R11）
- [x] 確認相關依賴已就位

## 實作步驟

- [x] R1: `pre-bash.sh` 沒有 jq 時 deny
- [x] R2: `push-receipt-guard.py` 在 repo 內出錯時 deny，並加 git 總預算
- [x] R3: `completion-evidence-guard.py`、`goal-handoff-guard.py` 讀不到 transcript 時擋一次
- [x] R4: `commit-attribution-guard.sh` 掃 `-F` / `--file` 訊息檔
- [x] R5: 保留放行條件（非 git、不符指令、沒有 sips、阻塞原因至少 6 字）
- [x] R6: 假 repo 實測逾時行為並記入 SPEC
- [x] R9: `git-add-guard.sh` 擋 stage / commit `.ai/`
- [x] R10: `agent-dispatch-guard.py` 擋裸名 role 與 `shoal:*` 帶 model
- [x] R11: `release-guard.sh` 擋發版指令（ask 改 deny）
- [x] registry：CL-021、CL-010、CL-012、AG-032 改 block；新增兩個 hook 條目

## 驗證

- [x] run-all、rules_audit、mutation gate、`jq -e` 通過
- [x] 測試通過（各 R 的正負向測試在對應 `hooks/tests/test_*.sh`）
- [x] 文件更新（SPEC 的 R6 實測與偏離）
