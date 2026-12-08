import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import place_seed
import run_sim
import studyjson


class PlaceSeedTests(unittest.TestCase):
    def study(self):
        return studyjson.build_study_json(run_sim.build_overrides("baseline", []), "fake0001")

    def test_seed_text_embeds_study_as_object_with_password(self):
        obj = json.loads(place_seed.seed_text(self.study(), "pw"))
        self.assertEqual(obj["password"], "pw")
        self.assertIsInstance(obj["study"], dict)
        self.assertEqual(obj["study"], json.loads(self.study()))

    def test_place_sim_writes_seed_and_clears_stale_consumed(self):
        with tempfile.TemporaryDirectory() as d:
            docs = Path(d) / "Documents"
            docs.mkdir()
            (docs / place_seed.CONSUMED_NAME).write_text("old")
            dest = place_seed.place_sim("{}", docs=docs)
            self.assertEqual(dest, docs / place_seed.SEED_NAME)
            self.assertEqual(dest.read_text(), "{}")
            self.assertFalse((docs / place_seed.CONSUMED_NAME).exists())

    def test_phone_command_targets_udid_and_app_container_with_timeout(self):
        cmd = place_seed.phone_command("UDID-1")
        self.assertEqual(cmd[:2], ["timeout", "60"])
        self.assertIn("afcclient", cmd)
        self.assertEqual(cmd[cmd.index("-u") + 1], "UDID-1")
        self.assertEqual(cmd[cmd.index("--container") + 1], "harvard.lab.onnela.beiwe.ios")

    def test_afc_commands_put_into_documents_and_list_and_quit(self):
        lines = place_seed.afc_commands(Path("/tmp/x/seed.json")).splitlines()
        self.assertEqual(lines[0], "mkdir Documents")
        self.assertEqual(lines[1], f"put /tmp/x/seed.json Documents/{place_seed.SEED_NAME}")
        self.assertEqual(lines[-1], "quit")

    def test_phone_target_prints_command_and_runs_nothing_without_run(self):
        with tempfile.TemporaryDirectory() as d:
            rc = place_seed.main(["--target", "phone", "--udid", "U1", "--settings", "baseline", "--out", d])
            self.assertEqual(rc, 0)
            obj = json.loads((Path(d) / place_seed.SEED_NAME).read_text())
            # a phone has the sensors: none forced off
            self.assertTrue(obj["study"]["studySettings"]["device_settings"]["accelerometer"])

    def test_phone_requires_udid(self):
        with self.assertRaises(SystemExit):
            place_seed.main(["--target", "phone", "--settings", "baseline"])

    def test_sim_seed_forces_lacking_sensors_off(self):
        with tempfile.TemporaryDirectory() as d:
            with mock.patch.object(place_seed, "place_sim", return_value=Path(d) / "x"):
                place_seed.main(["--target", "sim", "--settings", "baseline", "--out", d])
            obj = json.loads((Path(d) / place_seed.SEED_NAME).read_text())
            self.assertFalse(obj["study"]["studySettings"]["device_settings"]["accelerometer"])
    def test_run_afc_needs_no_timeout_binary_and_keeps_output_of_a_killed_run(self):
        import subprocess
        exc = subprocess.TimeoutExpired("afcclient", 1, output=b"afc:/ > a.csv\n", stderr=None)
        with mock.patch.object(place_seed.subprocess, "run", side_effect=exc) as run:
            out = place_seed.run_afc("U1", "ls\nquit\n", timeout=1)
        self.assertEqual(out, "afc:/ > a.csv\n")
        self.assertEqual(run.call_args[0][0][0], "afcclient")  # no "timeout" binary: macOS has none
        self.assertEqual(run.call_args[1]["timeout"], 1)


if __name__ == "__main__":
    unittest.main()
