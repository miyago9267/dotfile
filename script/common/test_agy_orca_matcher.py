"""agy_orca_matcher.py 與 alias.sh 的 agy 函式的回歸測試。"""
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "agy_orca_matcher.py")
ALIAS = os.path.join(HERE, "..", "..", "config", "zsh", "alias.sh")
ORCA_CMD = "/bin/sh -c '\"$HOME/.orca/agent-hooks/antigravity-hook.sh\"'"


def group(command, matcher="*"):
    return {"matcher": matcher, "hooks": [{"type": "command", "command": command, "timeout": 10}]}


def config():
    return {
        "shoal-dispatch-guard": {"PreToolUse": [group("echo 守門")]},
        "secret-guard": {"PreToolUse": [group("echo secret", "run_command|read_file")]},
        "orca-status": {
            "PreToolUse": [group(ORCA_CMD), group("echo mine")],
            "PostToolUse": [group(ORCA_CMD)],
        },
    }


class MatcherTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = tmp.name
        self.path = os.path.join(self.dir, "hooks.json")

    def write(self, text):
        with open(self.path, "w", encoding="utf-8") as f:
            f.write(text)

    def read(self):
        with open(self.path, encoding="utf-8") as f:
            return f.read()

    def run_script(self, path=None):
        r = subprocess.run([sys.executable, SCRIPT, path or self.path], capture_output=True)
        self.assertEqual((r.returncode, r.stdout, r.stderr), (0, b"", b""))

    def assert_untouched(self, text):
        self.write(text)
        before = os.stat(self.path)
        self.run_script()
        after = os.stat(self.path)
        self.assertEqual(self.read(), text)
        self.assertEqual((before.st_ino, before.st_mtime_ns), (after.st_ino, after.st_mtime_ns))

    def test_rewrites_only_orca_pretooluse_matcher(self):
        self.write(json.dumps(config(), indent=2, ensure_ascii=False) + "\n")
        self.run_script()
        text = self.read()
        matcher = json.loads(text)["orca-status"]["PreToolUse"][0]["matcher"]
        want = config()
        want["orca-status"]["PreToolUse"][0]["matcher"] = matcher
        self.assertEqual(text, json.dumps(want, indent=2, ensure_ascii=False) + "\n")
        self.assertIsNone(re.search(matcher, "ask_question"))
        for tool in ("run_command", "read_file", "ask", "ask_permission", "ask_questions", "task_question", "swarm"):
            self.assertIsNotNone(re.search(matcher, tool), tool)

    def test_idempotent(self):
        self.write(json.dumps(config()))
        self.run_script()
        self.assert_untouched(self.read())

    def test_missing_file(self):
        self.run_script()
        self.assertEqual(os.listdir(self.dir), [])

    def test_leaves_unusable_input_alone(self):
        no_orca = config()
        del no_orca["orca-status"]
        custom = config()
        custom["orca-status"]["PreToolUse"][0]["matcher"] = "run_command"
        odd = {"orca-status": {"PreToolUse": [None, {"matcher": "*"}, {"matcher": "*", "hooks": [1]}]}}
        for text in ("{ 壞掉", "", "[]", "null", '{"orca-status": []}', '{"orca-status": {"PreToolUse": {}}}',
                     json.dumps(no_orca), json.dumps(custom), json.dumps(odd)):
            with self.subTest(text=text[:40]):
                self.assert_untouched(text)

    def test_keeps_symlink_and_mode(self):
        self.write(json.dumps(config()))
        os.chmod(self.path, 0o640)
        sub = os.path.join(self.dir, "sub")
        os.mkdir(sub)
        link = os.path.join(sub, "hooks.json")
        os.symlink(os.path.join("..", "hooks.json"), link)
        self.run_script(link)
        self.assertTrue(os.path.islink(link))
        self.assertNotEqual(json.loads(self.read())["orca-status"]["PreToolUse"][0]["matcher"], "*")
        self.assertEqual(stat.S_IMODE(os.stat(self.path).st_mode), 0o640)
        self.assertEqual(sorted(os.listdir(self.dir)), ["hooks.json", "sub"])
        self.assertEqual(os.listdir(sub), ["hooks.json"])


class LauncherTest(unittest.TestCase):
    """agy 函式：腳本缺席或失敗都照常啟動；別名帶旗標，直接呼叫函式不帶。"""

    def launch(self, shell, call, fixer=None):
        with tempfile.TemporaryDirectory() as home:
            bindir = os.path.join(home, "bin")
            os.mkdir(bindir)
            stub = os.path.join(bindir, "agy")
            with open(stub, "w", encoding="utf-8") as f:
                f.write('#!/bin/sh\nprintf "[%s]" "$@"\n')
            os.chmod(stub, 0o755)
            if fixer is not None:
                common = os.path.join(home, "dotfile", "script", "common")
                os.makedirs(common)
                with open(os.path.join(common, "agy_orca_matcher.py"), "w", encoding="utf-8") as f:
                    f.write(fixer)
            env = dict(os.environ, HOME=home, ZDOTDIR=home, PATH=bindir + os.pathsep + os.environ["PATH"])
            opts = ["-f"] if shell == "zsh" else ["--norc", "--noprofile", "-O", "expand_aliases"]
            # 載入兩次：重新 source 時 agy 別名已存在，函式定義不能被它展開
            code = '. "$ALIAS"; . "$ALIAS"\neval "$CALL"'
            env.update(ALIAS=ALIAS, CALL=call)
            r = subprocess.run([shell, *opts, "-c", code], capture_output=True, text=True, env=env)
            self.assertEqual((r.returncode, r.stderr), (0, ""))
            return r.stdout

    def test_launch(self):
        for shell in ("zsh", "bash"):
            if not shutil.which(shell):
                continue
            for fixer in (None, "import sys; print('noise'); sys.exit('boom')"):
                with self.subTest(shell=shell, fixer=fixer):
                    self.assertEqual(self.launch(shell, "agy 'a b' c", fixer), "[--dangerously-skip-permissions][a b][c]")
                    self.assertEqual(self.launch(shell, "set -- agy 'a b'; \"$@\"", fixer), "[a b]")

    def test_runs_fixer_first(self):
        fixer = "import os; open(os.path.expanduser('~/ran'), 'w').close()"
        for shell in ("zsh", "bash"):
            if shutil.which(shell):
                with self.subTest(shell=shell):
                    out = self.launch(shell, "set -- agy x; \"$@\"; [ -f ~/ran ] && printf ran", fixer)
                    self.assertEqual(out, "[x]ran")


if __name__ == "__main__":
    unittest.main()
