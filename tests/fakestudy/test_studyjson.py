import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path

import studyjson


class StudyJsonTests(unittest.TestCase):
    def build(self, overrides=None, pid="fake0001"):
        return json.loads(studyjson.build_study_json(overrides or {}, pid, studyjson.PUBLIC_KEY_FIXTURE))

    def test_parses_with_key_host_patient(self):
        s = self.build()
        self.assertTrue(s["studySettings"]["client_public_key"].startswith("MII"))
        self.assertNotIn("\n", s["studySettings"]["client_public_key"])
        self.assertTrue(s["customApiUrl"].endswith(".invalid"))
        self.assertEqual(s["patientId"], "fake0001")
        self.assertTrue(s["participantConsented"])
        self.assertEqual(s["studySettings"]["ios_plist"], {})

    def test_overrides_applied_to_device_settings(self):
        s = self.build({"gps": False, "accelerometer_frequency": 5})
        d = s["studySettings"]["device_settings"]
        self.assertFalse(d["gps"])
        self.assertEqual(d["accelerometer_frequency"], 5)
        self.assertTrue(d["gyro"])  # baseline kept

    def test_study_level_overrides(self):
        s = self.build({"participantConsented": False, "patientId": "other1"})
        self.assertFalse(s["participantConsented"])
        self.assertEqual(s["patientId"], "other1")
        self.assertNotIn("participantConsented", s["studySettings"]["device_settings"])

    def test_every_knob_set_differs_from_baseline_in_one_knob(self):
        base_dev, _ = studyjson.merged({})
        for name, ov in studyjson.knob_sets().items():
            with self.subTest(name=name):
                self.assertLessEqual(len(ov), 3 if name.startswith("wifi") else 1)
                dev, study = studyjson.merged(ov)
                diffs = [k for k in dev if dev[k] != base_dev.get(k, object())] + list(study)
                self.assertEqual(len(diffs), len(ov))
                json.loads(studyjson.build_study_json(ov, "fake0001", studyjson.PUBLIC_KEY_FIXTURE))

    def test_wifi_sets(self):
        sets = studyjson.knob_sets()
        dev, _ = studyjson.merged(sets["wifi"])
        self.assertEqual((dev["wifi"], dev["wifi_log_frequency_seconds"], dev["use_anonymized_hashing"]), (True, 30, True))
        self.assertIs(studyjson.merged(sets["wifi_plain"])[0]["use_anonymized_hashing"], False)
        self.assertIs(studyjson.merged({})[0]["wifi"], False)
        self.assertNotIn("use_anonymized_hashing", studyjson.merged(sets["wifi_no_key"])[0])
        self.assertNotIn("use_anonymized_hashing", studyjson.merged(sets["baseline"])[0])

    def test_missing_key_uses_placeholder(self):
        s = json.loads(studyjson.build_study_json({}, "p1", Path("/nonexistent/key.txt")))
        self.assertTrue(s["studySettings"]["client_public_key"].startswith("MII"))

    def test_launch_line_and_cli_files(self):
        with tempfile.TemporaryDirectory() as d:
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                rc = studyjson.main(["--set", "gps_fuzz_on", "--out-dir", d, "--gps-seed", "42.3,-71.1"])
            self.assertEqual(rc, 0)
            settings = json.loads((Path(d) / "settings.json").read_text())
            self.assertTrue(settings["device_settings"]["use_gps_fuzzing"])
            self.assertEqual(settings["gps_seed"], {"lat": 42.3, "lon": -71.1})
            self.assertEqual(settings["patient_id"], "fake0001")
            js = (Path(d) / "study.json").read_text()
            line = studyjson.launch_line(js, "pw")
            self.assertIn("BEIWE_KEEP_SCREEN_ON=1", line)
            self.assertTrue(line.startswith("idevicedebug -e"))


if __name__ == "__main__":
    unittest.main()
