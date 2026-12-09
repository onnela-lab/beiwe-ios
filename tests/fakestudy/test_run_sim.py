import tempfile
import unittest
from pathlib import Path

import run_sim


class RunSimTests(unittest.TestCase):
    def test_sim_lacking_sensors_forced_off_and_set_kept(self):
        ov = run_sim.build_overrides("gps_fuzz_on", ["reachability"])
        self.assertTrue(ov["use_gps_fuzzing"])
        for flag in run_sim.SIM_LACKS + ["reachability"]:
            self.assertFalse(ov[flag])
        self.assertNotIn("gps", ov)

    def test_unknown_set_exits(self):
        with self.assertRaises(SystemExit):
            run_sim.build_overrides("nope", [])

    def test_stream_stats_counts_rows_not_header_or_continuation_lines(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "fake0001_ios_log_1796144555905.csv").write_text(
                "timestamp,x\n1796144555905,a\n1796144556905,b\nsecond line of free text\n")
            (Path(d) / "fake0001_gps_1796144555905.csv").write_text("timestamp,lat\n1796144555905,1\n")
            out = run_sim.stream_stats(Path(d), 0, 60000)
        self.assertIn("| ios_log | 1 | 2 | 2.0 |", out)
        self.assertIn("| gps | 1 | 1 | 1.0 |", out)


if __name__ == "__main__":
    unittest.main()
