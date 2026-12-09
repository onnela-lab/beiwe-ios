"""keygen.py keys-dir guard: refuse a dir that is tracked or not ignored by the git tree it sits in."""
import os
import subprocess
import tempfile
import unittest
import unittest.mock
from pathlib import Path

import keygen


def git(repo, *args):
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True)


class KeysDirGuard(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.repo = Path(self._tmp.name) / "repo"
        self.repo.mkdir()
        git(self.repo, "init", "-q")
        (self.repo / ".gitignore").write_text("ignored/\n")

    def tearDown(self):
        self._tmp.cleanup()

    def test_ignored_dir_is_accepted_even_if_missing(self):
        self.assertIsNone(keygen.keys_dir_problem(str(self.repo / "ignored" / "keys")))

    def test_not_ignored_dir_is_refused(self):
        self.assertIn("not ignored", keygen.keys_dir_problem(str(self.repo / "plain" / "keys")))

    def test_dir_with_tracked_file_is_refused(self):
        d = self.repo / "ignored"
        d.mkdir()
        (d / "public.pem").write_text("x")
        git(self.repo, "add", "-f", "ignored/public.pem")
        self.assertIn("tracked", keygen.keys_dir_problem(str(d)))

    def test_dir_outside_any_git_tree_is_accepted(self):
        with tempfile.TemporaryDirectory() as d:
            if subprocess.run(["git", "-C", d, "rev-parse"], capture_output=True).returncode == 0:
                self.skipTest("temp dir sits inside a git tree")
            self.assertIsNone(keygen.keys_dir_problem(os.path.join(d, "keys")))

    def test_default_dir_of_this_repo_is_accepted(self):
        self.assertIsNone(keygen.keys_dir_problem(keygen.keys_dir()))

    def test_main_refuses_and_writes_nothing(self):
        d = self.repo / "plain" / "keys"
        old = os.environ.get("FAKESTUDY_KEYS")
        os.environ["FAKESTUDY_KEYS"] = str(d)
        try:
            with unittest.mock.patch("sys.argv", ["keygen.py"]), unittest.mock.patch("sys.stderr"):
                self.assertEqual(keygen.main(), 2)
        finally:
            if old is None:
                del os.environ["FAKESTUDY_KEYS"]
            else:
                os.environ["FAKESTUDY_KEYS"] = old
        self.assertFalse(d.exists())


if __name__ == "__main__":
    unittest.main()
