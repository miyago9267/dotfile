"""strip_orca.py 的回歸測試：位元組 I/O、UTF-8 + LF 輸出、Orca 清理與 Claude settings 改寫。"""
import json
import os
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
FILTER = os.path.join(HERE, "strip_orca.py")
CLAUDE_SETTINGS = "config/ai/claude/settings.json"


def run(data, *args):
    """以 git 實際呼叫的環境執行 filter（不帶 PYTHONUTF8 / PYTHONIOENCODING）。"""
    env = os.environ.copy()
    env.pop("PYTHONUTF8", None)
    env.pop("PYTHONIOENCODING", None)
    return subprocess.run([sys.executable, FILTER, *args], input=data, capture_output=True, env=env)


class StripOrcaTest(unittest.TestCase):
    def test_output_is_lf_only(self):
        r = run(b'{\r\n  "a": 1\r\n}\r\n')
        self.assertEqual(r.returncode, 0)
        self.assertNotIn(b"\r\n", r.stdout)
        self.assertEqual(json.loads(r.stdout), {"a": 1})

    def test_non_ascii_does_not_block_strip(self):
        # 「能」的 UTF-8 尾位元組 0xBD 在 cp950 會和後面的反斜線合成一個字，文字模式讀入就解析失敗、Orca hook 原樣漏出
        keep = {"hooks": [{"type": "command", "command": "echo 中文 😀"}]}
        src = {
            "說明": "功能\\",
            "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "bash ~/.orca/x.sh"}]}, keep]},
        }
        r = run(json.dumps(src, ensure_ascii=False).encode("utf-8"))
        self.assertEqual(r.returncode, 0)
        self.assertEqual(json.loads(r.stdout.decode("utf-8")), {"說明": "功能\\", "hooks": {"Stop": [keep]}})

    def test_strips_orca_hook(self):
        src = {
            "hooks": {
                "Stop": [
                    {"hooks": [{"type": "command", "command": "bash ~/.orca/x.sh"}]},
                    {"hooks": [{"type": "command", "command": "echo ok"}]},
                ]
            },
            "keep": 1,
        }
        r = run(json.dumps(src).encode("utf-8"))
        self.assertEqual(r.returncode, 0)
        self.assertEqual(
            json.loads(r.stdout),
            {"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo ok"}]}]}, "keep": 1},
        )

    def test_all_orca_hooks_keeps_rest(self):
        src = {
            "hooks": {
                "Stop": [{"hooks": [{"type": "command", "command": "bash ~/.orca/x.sh"}]}],
                "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "bash ~/.orca/y.sh"}]}],
            },
            "keep": 1,
        }
        r = run(json.dumps(src).encode("utf-8"))
        self.assertEqual(r.returncode, 0)
        self.assertEqual(json.loads(r.stdout), {"keep": 1})

    def test_claude_settings_model(self):
        r = run(b'{"model": "sonnet", "autoMode": true, "x": 1}', CLAUDE_SETTINGS)
        self.assertEqual(r.returncode, 0)
        self.assertEqual(json.loads(r.stdout), {"model": "opus[1m]", "x": 1})

    def test_non_json_passthrough_bytes(self):
        raw = b"not json\r\nline2\n"
        r = run(raw)
        self.assertEqual(r.returncode, 0)
        self.assertEqual(r.stdout, raw)


if __name__ == "__main__":
    unittest.main()
