"""A failed decrypt must fail the run: decrypt.py exit code -> verify.py FAIL row -> runner exit code.

Python tooling, so a unit test is the right tier (no app code, no UI)."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import run_phone
import run_sim
import test_decrypt
import test_verify

HERE = Path(__file__).resolve().parent


class DecryptFailureFailsRun(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.pulled, self.dec = self.tmp / "pulled", self.tmp / "decrypted"
        self.pulled.mkdir()
        # not base64 at all: the key line cannot be read, so the whole file is undecryptable
        (self.pulled / "fake0001_gps_1800000000000.csv").write_text("not a beiwe file\nnor this\n")
        self.priv, _ = test_decrypt.make_pair(str(self.tmp))
        (self.tmp / "settings.json").write_text(json.dumps(test_verify.settings()))

    def tearDown(self):
        self._tmp.cleanup()

    def decrypt_corrupt(self):
        d = subprocess.run([sys.executable, "-I", str(HERE / "decrypt.py"), "--key", self.priv, "--in",
                            str(self.pulled), "--out", str(self.dec)], text=True, capture_output=True)
        # the files that did decrypt are fine, so verify alone would pass
        test_verify.make_good(self.dec)
        return d

    def verify_cli(self, *extra):
        report = self.tmp / "r.md"
        v = subprocess.run([sys.executable, "-I", str(HERE / "verify.py"), "--dir", str(self.dec), "--settings",
                            str(self.tmp / "settings.json"), "--window", str(test_verify.S), str(test_verify.END),
                            "--report", str(report), *extra], text=True, capture_output=True)
        return v, report.read_text() if report.exists() else ""

    def test_verify_decrypt_rc_adds_a_decrypt_fail_row(self):
        d = self.decrypt_corrupt()
        self.assertNotEqual(d.returncode, 0, d.stderr)
        v, md = self.verify_cli("--decrypt-rc", str(d.returncode))
        self.assertEqual(v.returncode, 1, v.stderr)
        self.assertRegex(md, r"\| \(files\) \| decrypt \| FAIL \|")

    def test_verify_without_decrypt_rc_is_unchanged(self):
        self.decrypt_corrupt()
        v, md = self.verify_cli()
        self.assertEqual(v.returncode, 0, md)
        self.assertNotIn("| decrypt |", md)

    def test_runner_helper_fails_the_run_after_a_failed_decrypt(self):
        d = self.decrypt_corrupt()
        v = run_sim.run_verify(self.dec, self.tmp, test_verify.S, test_verify.END, d.returncode)
        self.assertEqual(v.returncode, 1, v.stderr)
        self.assertEqual(run_sim.combine_exit(v.returncode, d.returncode), 1)
        self.assertIn("| decrypt | FAIL |", (self.tmp / "verify-report.md").read_text())

    def test_combine_exit_takes_first_nonzero(self):
        self.assertEqual(run_sim.combine_exit(0, 0), 0)
        self.assertEqual(run_sim.combine_exit(0, 1), 1)
        self.assertEqual(run_sim.combine_exit(2, 1), 2)
        self.assertEqual(run_sim.combine_exit(0, 0, 3), 3)

    def test_phone_runner_shares_the_helper(self):
        self.assertIs(run_phone.run_sim.run_verify, run_sim.run_verify)


if __name__ == "__main__":
    unittest.main()
