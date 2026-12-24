"""rules_audit.py 的回歸測試：假 repo 內一個綠案例，加上各種紅案例。"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import rules_audit as ra  # noqa: E402

AUDIT = os.path.join(HERE, "rules_audit.py")
EXC = "rule-" + "exception:"  # 避免本檔被真 repo 的破例掃描誤判
BULLETS = {
    "config/ai/AGENTS.md": ["規則一", "規則二\n  續行"],
    "config/ai/claude/AGENTS.md": ["規則三"],
    "config/ai/memories/MEMORY.md": ["規則四"],
    "config/ai/personal-model/PROFILE.md": ["規則五"],
    "config/ai/personas/claude.md": ["規則六"],
}
H = "config/ai/claude/hooks/"


def write(root, rel, body):
    p = os.path.join(root, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w", encoding="utf-8") as f:
        f.write(body)


def build(root):
    """綠案例：6 條規則（一條 block）、一個 block hook，全部登記齊全。"""
    rules, total, n = [], 0, 0
    for rel, items in BULLETS.items():
        body = "# t\n\n" + "".join(f"- {b}\n" for b in items)
        write(root, rel, body)
        total += len(body.encode())
        for b in items:
            n += 1
            rules.append({"id": f"AG-{n:03d}", "file": rel, "text_sha": ra.sha(b), "layer": "judgment",
                          "enforcer": None, "test": None, "origin": "x"})
    rules[0].update(layer="block", enforcer=H + "g.sh", test=H + "tests/test_g.sh")
    write(root, H + "g.sh", "exit 0\n")
    write(root, H + "tests/test_g.sh", "exit 0\n")
    write(root, "config/ai/claude/settings.json", json.dumps(
        {"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "bash ~/dotfile/" + H + "g.sh"}]}]}}))
    hooks = [{"id": "HK-001", "path": H + "g.sh", "layer": "block", "test": H + "tests/test_g.sh", "origin": "x"}]
    reg = {"text_budget_bytes": total, "rules": rules, "hooks": hooks}
    write(root, ra.REGISTRY, json.dumps(reg))
    return reg


def save(root, reg):
    write(root, ra.REGISTRY, json.dumps(reg))


def git(root, *args):
    subprocess.run(["git", "-C", root, *args], check=True, capture_output=True)


def run(root, today="2026-12-11", staged=False, rev=None):
    cmd = [sys.executable, "-I", AUDIT, "--root", root, "--today", today] + (["--staged"] if staged else [])
    if rev:
        cmd += ["--rev", rev]
    r = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8")
    return r.returncode, r.stderr


class AuditTest(unittest.TestCase):
    def setUp(self):
        self._t = tempfile.TemporaryDirectory()
        self.root = self._t.name
        self.reg = build(self.root)

    def tearDown(self):
        self._t.cleanup()

    def test_green(self):
        rc, err = run(self.root)
        self.assertEqual(rc, 0, err)

    def test_multiline_bullet_normalized(self):
        self.assertEqual(ra.sha("規則二\n   續行"), ra.sha("規則二 續行"))

    def test_unregistered_bullet(self):
        p = os.path.join(self.root, "config/ai/AGENTS.md")
        with open(p, "a", encoding="utf-8") as f:
            f.write("- 新規則沒登記\n")
        self.reg["text_budget_bytes"] += 100
        save(self.root, self.reg)
        rc, err = run(self.root)
        self.assertEqual(rc, 1)
        self.assertIn("未登記的 bullet", err)
        self.assertIn("修法", err)

    def test_stale_sha(self):
        self.reg["rules"][1]["text_sha"] = "000000000000"
        save(self.root, self.reg)
        rc, err = run(self.root)
        self.assertEqual(rc, 1)
        self.assertIn("找不到對應 bullet", err)

    def test_block_without_test(self):
        self.reg["rules"][0]["test"] = None
        save(self.root, self.reg)
        rc, err = run(self.root)
        self.assertEqual(rc, 1)
        self.assertIn("沒有 test", err)

    def test_block_test_file_missing(self):
        os.remove(os.path.join(self.root, H + "tests/test_g.sh"))
        rc, err = run(self.root)
        self.assertEqual(rc, 1)
        self.assertIn("不存在", err)

    def test_block_enforcer_not_referenced(self):
        write(self.root, "config/ai/claude/settings.json", '{"hooks": {}}')
        rc, err = run(self.root)
        self.assertEqual(rc, 1)
        self.assertIn("沒被 settings.json", err)

    def test_unregistered_hook(self):
        write(self.root, "config/ai/claude/settings.json", json.dumps({"hooks": {"Stop": [{"hooks": [
            {"command": "bash ~/dotfile/" + H + "g.sh"}, {"command": "python3 ~/dotfile/" + H + "new.py"}]}]}}))
        rc, err = run(self.root)
        self.assertEqual(rc, 1)
        self.assertIn("new.py", err)

    def test_expired_exception(self):
        write(self.root, "notes.md", f"# {EXC} AG-001 reason=測試 expires=2026-01-01 approver=Miyago\n")
        rc, err = run(self.root)
        self.assertEqual(rc, 1)
        self.assertIn("已於 2026-01-01 過期", err)

    def test_exception_missing_field(self):
        write(self.root, "notes.md", f"# {EXC} AG-001 reason=測試 expires=2027-01-01\n")
        rc, err = run(self.root)
        self.assertEqual(rc, 1)
        self.assertIn("缺 approver", err)

    def test_exception_unknown_id(self):
        write(self.root, "notes.md", f"# {EXC} ZZ-999 reason=x expires=2027-01-01 approver=m\n")
        rc, err = run(self.root)
        self.assertEqual(rc, 1)
        self.assertIn("不存在的 id", err)

    def test_valid_exception_passes(self):
        write(self.root, "notes.md", f"# {EXC} AG-001 reason=測試 用 expires=2027-01-01 approver=Miyago\n")
        rc, err = run(self.root)
        self.assertEqual(rc, 0, err)

    def test_over_budget(self):
        self.reg["text_budget_bytes"] -= 1
        save(self.root, self.reg)
        rc, err = run(self.root)
        self.assertEqual(rc, 1)
        self.assertIn("超出預算", err)


class StagedTest(unittest.TestCase):
    def setUp(self):
        self._t = tempfile.TemporaryDirectory()
        self.root = self._t.name
        self.reg = build(self.root)
        git(self.root, "init", "-q")
        git(self.root, "add", "-A")

    def tearDown(self):
        self._t.cleanup()

    def test_green(self):
        rc, err = run(self.root, staged=True)
        self.assertEqual(rc, 0, err)

    def test_worktree_unregistered_bullet_ignored(self):
        with open(os.path.join(self.root, "config/ai/AGENTS.md"), "a", encoding="utf-8") as f:
            f.write("- 工作區未 stage 的新規則\n")
        rc, err = run(self.root, staged=True)
        self.assertEqual(rc, 0, err)
        rc, _ = run(self.root)
        self.assertEqual(rc, 1)

    def test_staged_unregistered_bullet_fails(self):
        with open(os.path.join(self.root, "config/ai/AGENTS.md"), "a", encoding="utf-8") as f:
            f.write("- 已 stage 的新規則\n")
        git(self.root, "add", "config/ai/AGENTS.md")
        rc, err = run(self.root, staged=True)
        self.assertEqual(rc, 1)
        self.assertIn("未登記的 bullet", err)

    def test_test_file_only_in_worktree_fails(self):
        git(self.root, "rm", "-q", "--cached", H + "tests/test_g.sh")
        rc, err = run(self.root, staged=True)
        self.assertEqual(rc, 1)
        self.assertIn("test_g.sh 不存在", err)
        rc, _ = run(self.root)
        self.assertEqual(rc, 0)

    def test_staged_exception_scanned_worktree_ignored(self):
        write(self.root, "notes.md", f"# {EXC} ZZ-999 reason=x expires=2027-01-01 approver=m\n")
        rc, err = run(self.root, staged=True)
        self.assertEqual(rc, 0, err)
        git(self.root, "add", "notes.md")
        rc, err = run(self.root, staged=True)
        self.assertEqual(rc, 1)
        self.assertIn("不存在的 id", err)


class RevTest(unittest.TestCase):
    def setUp(self):
        self._t = tempfile.TemporaryDirectory()
        self.root = self._t.name
        self.reg = build(self.root)
        git(self.root, "init", "-q")
        git(self.root, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "add", "-A")
        self.commit("base")

    def tearDown(self):
        self._t.cleanup()

    def commit(self, msg):
        git(self.root, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", msg)

    def test_clean_commit_ok(self):
        rc, err = run(self.root, rev="HEAD")
        self.assertEqual(rc, 0, err)

    def test_commit_with_unregistered_bullet_fails(self):
        with open(os.path.join(self.root, "config/ai/AGENTS.md"), "a", encoding="utf-8") as f:
            f.write("- 提交裡的新規則\n")
        git(self.root, "add", "-A")
        self.commit("bad")
        rc, err = run(self.root, rev="HEAD")
        self.assertEqual(rc, 1)
        self.assertIn("未登記的 bullet", err)
        rc, err = run(self.root, rev="HEAD~1")
        self.assertEqual(rc, 0, err)

    def test_worktree_and_index_ignored(self):
        with open(os.path.join(self.root, "config/ai/AGENTS.md"), "a", encoding="utf-8") as f:
            f.write("- 只在工作區與 index\n")
        git(self.root, "add", "-A")
        rc, err = run(self.root, rev="HEAD")
        self.assertEqual(rc, 0, err)

    def test_exception_in_commit_scanned(self):
        write(self.root, "notes.md", f"# {EXC} ZZ-999 reason=x expires=2027-01-01 approver=m\n")
        git(self.root, "add", "-A")
        self.commit("exc")
        rc, err = run(self.root, rev="HEAD")
        self.assertEqual(rc, 1)
        self.assertIn("notes.md:1", err)
        self.assertIn("不存在的 id", err)

    def test_bad_rev_fails(self):
        rc, err = run(self.root, rev="nope")
        self.assertNotEqual(rc, 0)


class OutputEncodingTest(unittest.TestCase):
    def test_stderr_is_utf8_when_locale_is_not(self):
        # Windows 管線預設用 ANSI code page（cp950 等），hook 擷取到的訊息會變亂碼
        with tempfile.TemporaryDirectory() as root:
            env = {**os.environ, "PYTHONIOENCODING": "cp950"}
            r = subprocess.run([sys.executable, AUDIT, "--root", root], capture_output=True, env=env)
        self.assertIn("找不到".encode("utf-8"), r.stderr)


if __name__ == "__main__":
    unittest.main()
