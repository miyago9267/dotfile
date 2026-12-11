# git-hooks

`core.hooksPath` 指向本目錄（`script/common/setup_dotfiles.sh` 會設定，也可手動
`git config core.hooksPath "$PWD/script/git-hooks"`）。

`pre-commit`：staged 檔案碰到下列路徑時，commit 前先跑對應測試；失敗會擋下並印出重跑指令。

| staged 路徑 | 執行 |
| --- | --- |
| `config/ai/claude/hooks/**`、`config/ai/shared/jev/**` | `bash config/ai/claude/hooks/tests/run-all.sh`（約 2 分鐘） |
| `script/utils/agent-secret*`、`script/utils/tests/**` | `bash script/utils/tests/test_agent_secret.sh`（約 30 秒） |
| `config/ai/claude/settings.json` | `jq -e .`（讀 index 內容） |

- 逃生門：`DOTFILE_SKIP_TESTS=1 git commit ...`（會印提醒；不要用 `--no-verify`）。
- 測試跑的是工作區內容，不是 staged 內容；部分 stage 時會印警告。
- 缺 `jq` 或 `python3` 時印提示並略過，不擋 commit。
- hook 自身的測試：`bash script/git-hooks/tests/test_pre_commit.sh`。

`pre-push`：對每個被推送的 tip 跑 `rules_audit.py --rev <sha>`（讀該 commit 的 tree）。補 pre-commit 的競態缺口：
pre-commit 稽核 hook 當下的 index，但 git 在 hook 跑完後才寫 tree，期間別的 session 的 `git add` 會混進提交。
失敗就擋 push；修好後再提交一次，不要用 `--no-verify`。刪除 ref 放行，缺 `python3` 時印提示放行。
`post-commit` 比對 pre-commit 記下的 tree 與實際 HEAD tree，不一致只印警告，不改提交。
測試：`bash script/git-hooks/tests/test_pre_push.sh`。
