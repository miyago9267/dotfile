#!/usr/bin/env python3
"""git clean filter：從 JSON config 移除 Orca 注入的 hook 與 plugin。

Orca 會直接改寫 symlink 到 dotfile 的 config；本 filter 讓 commit 只保留可攜內容，
working copy 仍保留 Orca 設定。以位元組讀寫：JSON 以 UTF-8 + LF 輸出，輸入不是 JSON 時
原樣輸出同樣的位元組（Windows 不受 locale 編碼與 CRLF 影響）。

另外，檔名（git filter 的 %f）是 config/ai/claude/settings.json 時，會處理 Claude Code
寫回的執行期狀態：
- model 若存在，一律寫成 "opus[1m]"（/model 切換不進版控）
- 頂層的 autoMode、remoteControlAtStartup、autoCompactEnabled 直接移除
其他檔案不受影響。

用法：python3 strip_orca.py [檔名] < file > cleaned
"""
import json
import re
import sys

ORCA = re.compile(r"\.orca/|ORCA_|orca-opencode-status")
DROP = object()
CLAUDE_SETTINGS = "config/ai/claude/settings.json"
CLAUDE_MODEL = "opus[1m]"
CLAUDE_RUNTIME_KEYS = ("autoMode", "remoteControlAtStartup", "autoCompactEnabled")


def is_orca(value):
    if isinstance(value, str):
        return bool(ORCA.search(value))
    return isinstance(value, dict) and isinstance(value.get("command"), str) and bool(ORCA.search(value["command"]))


def clean(value):
    if isinstance(value, list):
        out = []
        for item in value:
            if is_orca(item):
                continue
            item = clean(item)
            if item is not DROP:
                out.append(item)
        return DROP if value and not out else out
    if isinstance(value, dict):
        out = {}
        for key, item in value.items():
            item = clean(item)
            if item is DROP:
                # matcher 的 hooks 清單清空就丟整個 matcher；頂層 hooks 事件表清空只移除這個 key
                if key == "hooks" and isinstance(value[key], list):
                    return DROP
                continue
            out[key] = item
        return DROP if value and not out else out
    return value


def main():
    raw = sys.stdin.buffer.read()
    try:
        data = json.loads(raw)
    except ValueError:
        sys.stdout.buffer.write(raw)
        return
    data = clean(data)
    if len(sys.argv) > 1 and sys.argv[1] == CLAUDE_SETTINGS and isinstance(data, dict):
        if "model" in data:
            data["model"] = CLAUDE_MODEL
        for key in CLAUDE_RUNTIME_KEYS:
            data.pop(key, None)
    out = json.dumps({} if data is DROP else data, indent=2, ensure_ascii=False) + "\n"
    sys.stdout.buffer.write(out.encode("utf-8"))


if __name__ == "__main__":
    main()
