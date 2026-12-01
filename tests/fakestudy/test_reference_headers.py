"""App header definitions (read as Swift text, no Swift run) must equal the backend iOS reference headers."""
import re
import unittest
from pathlib import Path

from reference_headers import REFERENCE_HEADERS

ROOT = Path(__file__).resolve().parents[2]
BEIWE = ROOT / "Beiwe"
CORE = ROOT / "BeiweCore" / "Sources" / "BeiweCore"

# stream -> (swift file, variable name)
SOURCES = {
    "accel": (BEIWE / "Managers/AccelerometerManager.swift", "accelerometer_headers"),
    "gyro": (BEIWE / "Managers/GyroManager.swift", "headers"),
    "magnetometer": (BEIWE / "Managers/MagnetometerManager.swift", "magnetometer_headers"),
    "proximity": (BEIWE / "Managers/ProximityManager.swift", "proximity_headers"),
    "reachability": (BEIWE / "Managers/ReachabilityManager.swift", "reachability_headers"),
    "ios_log": (BEIWE / "Managers/AppEventManager.swift", "app_event_headers"),
    "powerState": (CORE / "PowerStateManagerLogic.swift", "powerStateCsvHeaders"),
    "devicemotion": (CORE / "DeviceMotionManagerLogic.swift", "deviceMotionCsvHeaders"),
    "gps": (CORE / "GPSManagerLogic.swift", "gpsCsvHeaders"),
    "surveyTimings": (BEIWE / "Controllers/TrackingSurveyPresenter.swift", "timingsHeaders"),
    "surveyAnswers": (BEIWE / "Controllers/TrackingSurveyPresenter.swift", "headers"),
}


def swift_list(path: Path, name: str) -> str:
    text = path.read_text()
    m = re.search(r"\b(?:let|var)\s+" + re.escape(name) + r"\s*(?::\s*\[String\])?\s*=\s*\[(.*?)\]", text, re.S)
    if not m:
        raise AssertionError(f"{name} not found in {path}")
    body = re.sub(r"//[^\n]*", "", m.group(1))  # drop line comments
    return ",".join(re.findall(r'"([^"]*)"', body))


class ReferenceHeaderTests(unittest.TestCase):
    def test_every_stream_is_compared_or_listed(self):
        # voiceRecording is mp4/wav, not csv: nothing to compare. Every csv stream must have a source.
        self.assertEqual(set(SOURCES), set(REFERENCE_HEADERS))

    def test_app_headers_match_backend_reference(self):
        for stream, (path, name) in SOURCES.items():
            with self.subTest(stream=stream):
                self.assertEqual(swift_list(path, name), REFERENCE_HEADERS[stream])

    def test_parser_catches_a_difference(self):
        tmp = Path(__file__).with_name("_tmp_swift_probe.swift")
        tmp.write_text('let probe_headers = [\n "timestamp",\n // c\n "x",\n]\n')
        try:
            self.assertEqual(swift_list(tmp, "probe_headers"), "timestamp,x")
        finally:
            tmp.unlink()


if __name__ == "__main__":
    unittest.main()
