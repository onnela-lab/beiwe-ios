import io
import json
import os
import shlex
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import run_phone
import run_sim


class RunPhoneTests(unittest.TestCase):
    def test_baseline_for_phone_keeps_all_eight_sensors_on(self):
        ov = run_sim.build_overrides("baseline", [], lacks=[])
        merged = {**run_phone.studyjson.BASELINE, **ov}
        for flag in run_phone.studyjson.SENSOR_FLAGS:
            self.assertTrue(merged[flag], flag)

    def test_udid_read_from_devices_file(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "devices.json"
            p.write_text(json.dumps({"devices": {"device-a": {"udid": "TESTUDID"}}}))
            with mock.patch.dict(os.environ, {"FAKESTUDY_DEVICES_FILE": str(p)}):
                self.assertEqual(run_phone.udid_for("device-a"), "TESTUDID")
                with self.assertRaises(SystemExit):
                    run_phone.udid_for("device-b")

    def test_udid_needs_the_devices_file_env(self):
        env = {k: v for k, v in os.environ.items() if k != "FAKESTUDY_DEVICES_FILE"}
        with mock.patch.dict(os.environ, env, clear=True):
            with self.assertRaises(SystemExit):
                run_phone.udid_for("device-a")

    def test_unknown_device_stops_before_any_phone_work(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "devices.json"
            p.write_text(json.dumps({"devices": {"device-a": {"udid": "TESTUDID"}}}))
            key = Path(d) / "private.pem"
            key.write_text("x")
            with mock.patch.dict(os.environ, {"FAKESTUDY_DEVICES_FILE": str(p)}), \
                    mock.patch.object(run_phone, "afc", side_effect=AssertionError("phone touched")):
                with self.assertRaises(SystemExit):
                    run_phone.main(["--out", str(Path(d) / "o"), "--key", str(key), "--device", "device-b"])

    def test_no_device_named_stops(self):
        env = {k: v for k, v in os.environ.items() if k != "FAKESTUDY_DEVICE"}
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, env, clear=True):
            with self.assertRaises(SystemExit):
                run_phone.main(["--out", str(Path(d) / "o")])

    def test_reachability_rows_skip_header(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "fake0001_reachability_1796144555905.csv").write_text(
                "timestamp,event\n1796144555905,wifi\n1796144556905,cellular\n")
            self.assertEqual(run_phone.reachability_rows(Path(d), 1), ["1796144555905,wifi"])

    def test_data_names_strip_colour_and_other_patients(self):
        text = ("\x1b[0;30m\x1b[47mafc:\x1b[m /\x1b[m > fake0001_gps_1796144555905.csv\n"
                "uitest01_ios_log_1796150919948.csv\nfake0001_ios_log_1796144555906.csv\nnotes.txt\n")
        self.assertEqual(run_phone.data_names(text, "fake0001"),
                         ["fake0001_gps_1796144555905.csv", "fake0001_ios_log_1796144555906.csv"])

    def test_pull_gets_only_this_patients_files_flat(self):
        def fake_afc(udid, commands, timeout=120):
            if commands.startswith("ls"):
                return "afc:/ > fake0001_gps_1796144555905.csv\nuitest01_ios_log_1796150919948.csv\n"
            for line in commands.splitlines():
                _, src, dst = shlex.split(line)
                self.assertNotIn("uitest01", src)
                Path(dst).write_text("x")
            return ""

        with tempfile.TemporaryDirectory() as d, mock.patch.object(run_phone, "afc", fake_afc):
            n = run_phone.pull("U", Path(d) / "pulled", "fake0001")
            self.assertEqual(n, 1)  # same name listed in both folders, flat copy keeps one
            self.assertEqual([p.name for p in (Path(d) / "pulled").iterdir()], ["fake0001_gps_1796144555905.csv"])

    def test_data_names_since_ms_drops_older_keeps_equal(self):
        text = ("fake0001_gps_1796144555904.csv\nfake0001_gps_1796144555905.csv\nfake0001_gps_1796144555906.csv\n")
        self.assertEqual(run_phone.data_names(text, "fake0001", since_ms=1796144555905),
                         ["fake0001_gps_1796144555905.csv", "fake0001_gps_1796144555906.csv"])
        self.assertEqual(len(run_phone.data_names(text, "fake0001")), 3)  # default None: unchanged
        self.assertEqual(len(run_phone.data_names(text, "fake0001", since_ms=None)), 3)

    def test_pull_since_ms_gets_only_new_files_and_says_how_many_were_skipped(self):
        got = []

        def fake_afc(udid, commands, timeout=120):
            if commands.startswith("ls"):
                return "fake0001_gps_1796144555000.csv\nfake0001_gps_1796144556000.csv\n"
            for line in commands.splitlines():
                _, src, dst = shlex.split(line)
                got.append(Path(src).name)
                Path(dst).write_text("x")
            return ""

        with tempfile.TemporaryDirectory() as d, mock.patch.object(run_phone, "afc", fake_afc), \
                mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            n = run_phone.pull("U", Path(d) / "pulled", "fake0001", since_ms=1796144555500)
            self.assertEqual(n, 1)
        self.assertEqual(set(got), {"fake0001_gps_1796144556000.csv"})
        self.assertIn("since 1796144555500: 1 old files skipped", out.getvalue())

    def test_offline_errors_counts_rows_across_log_files(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a_ios_log_1.csv").write_text("x,upload ERROR: The Internet connection appears to be offline.\n")
            (Path(d) / "a_ios_log_2.csv").write_text("a\nb The Internet connection appears to be offline.\n")
            (Path(d) / "a_gps_1.csv").write_text("The Internet connection appears to be offline.\n")
            self.assertEqual(run_phone.offline_errors(Path(d)), 2)


if __name__ == "__main__":
    unittest.main()
