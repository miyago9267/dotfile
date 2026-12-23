#!/usr/bin/env python3
"""讓 Orca 注入 agy 的 PreToolUse hook 略過 ask_question。

Orca 的 hook 對每個工具都回 {"decision":"ask"}；agy 1.6.3 因此把 ask_question 導進權限確認流程，
畫面只剩題目與 Waiting...，選項不會出現。其他 hook 回 allow 蓋不過 ask，只能讓 matcher 不命中。
Orca 會重新寫回 matcher "*"，所以由 config/zsh/alias.sh 的 agy 函式在每次啟動前執行本腳本。

只改 orca-status.PreToolUse 裡 matcher 為 "*" 的 Orca 項目。檔案不存在、不是 JSON 或沒有
Orca 項目時不寫檔；任何情況都以 0 結束，不擋 agy 啟動。

用法：python3 agy_orca_matcher.py [hooks.json 路徑]
"""
import json
import os
import shutil
import sys
import tempfile

DEFAULT_PATH = "~/.gemini/config/hooks.json"
TOOL = "ask_question"


def not_equal(word):
    """回傳符合「不等於 word」的正規式；agy 用 Go RE2，沒有負向先行斷言，只能逐字分支。"""
    pattern = ".+"
    for char in reversed(word):
        pattern = f"(?:[^{char}].*|{char}{pattern})?"
    return f"^{pattern}$"


def is_orca(group):
    hooks = group.get("hooks")
    return isinstance(hooks, list) and any(
        isinstance(hook, dict) and ".orca/" in str(hook.get("command")) for hook in hooks
    )


def rewrite(data):
    """就地改寫 matcher，回傳是否有變更。"""
    status = data.get("orca-status") if isinstance(data, dict) else None
    groups = status.get("PreToolUse") if isinstance(status, dict) else None
    changed = False
    for group in groups if isinstance(groups, list) else ():
        if isinstance(group, dict) and group.get("matcher") == "*" and is_orca(group):
            group["matcher"] = not_equal(TOOL)
            changed = True
    return changed


def replace_file(target, content):
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(target), prefix=".hooks-")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(content)
        shutil.copymode(target, tmp)
        os.replace(tmp, target)
    except OSError:
        os.unlink(tmp)
        raise


def main():
    target = os.path.realpath(os.path.expanduser(sys.argv[1] if len(sys.argv) > 1 else DEFAULT_PATH))
    try:
        with open(target, "rb") as f:
            data = json.loads(f.read())
        if rewrite(data):
            replace_file(target, (json.dumps(data, indent=2, ensure_ascii=False) + "\n").encode("utf-8"))
    except (OSError, ValueError):
        pass


if __name__ == "__main__":
    main()
