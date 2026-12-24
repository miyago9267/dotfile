---
name: cicd-watch
description: "CI/CD watch：追蹤最新 pipeline status；失敗時 local fix，再次 push。"
when_to_use: "push 後追蹤最新 pipeline，失敗時讀 log、本地修復再 push"
tags: [ci, cd, pipeline, gh, fix]
shell: required
runtime-scope: claude-native
user-invocable: true
---

# /cicd-watch [run-id]

監控 CI/CD pipeline 執行結果，失敗時自動修復。

## 行為

1. 若提供 run-id，直接監控該 run
2. 若未提供，取當前 branch 最新的 run，確認 `headSha` 等於剛 push 的 commit（剛 push 完可能還沒出現，稍後再取一次）：
   `gh run list --branch <branch> --limit 3 --json databaseId,headSha,status,conclusion,name`
3. 等待 run 完成：背景派 `shoal:watcher`，完成時會自己結束並通知（見下方「等待方式」）
4. 成功 -> 回報一行摘要
5. 失敗 -> 由主對話讀 log（`gh run view <run-id> --log-failed`）、分析原因、本地修復、push，再回到第 2 步監控新的 run
6. 最多自動修復 3 輪；呼叫方交代只追蹤時，回報失敗原因就停

## 等待方式

- GitHub：watcher 執行 `gh run watch <run-id> --exit-status --compact --interval 15`。run 結束指令就結束，exit code 非 0 代表失敗
- GitLab：watcher 查 `glab ci get --pipeline-id <id> --output json` 的 `status`，到 `success`、`failed`、`canceled`、`skipped` 或 `manual` 為止
- brief 寫明 run-id、repo 路徑、上述指令、時間上限，以及要回傳的內容：最終狀態與失敗的 job 名稱
- watcher 只負責等待與回報，修復與 push 留在主對話
- `ScheduleWakeup` 只當保底：watcher 派不出去，或超過時間上限仍未結束時，才排下次醒來再查一次

## 使用時機

- `git push` 後，`hooks/git-push-ci-reminder.sh` 會提醒可用本 skill 追蹤
- 手動執行 `/cicd-watch` 查看當前 CI 狀態
- 手動執行 `/cicd-watch <run-id>` 追蹤特定 run
