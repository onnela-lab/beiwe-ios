"""Study JSON generator for BEIWE_UITEST_STUDY_JSON (Debug2 seeding, AppDelegate.seedUITestStudyIfRequested).

    python3 -I tests/fakestudy/studyjson.py --set baseline --patient-id fake0001 --out-dir OUT
    python3 -I tests/fakestudy/studyjson.py --list

Prints the JSON and an idevicedebug launch line (prints only, runs nothing). Writes OUT/study.json and
OUT/settings.json (what verify.py needs). Every knob set is the baseline with exactly one knob changed, except the
Wi-Fi sets (`wifi`, `wifi_plain`: flag + frequency + hashing key, three knobs).
"""
import argparse
import copy
import json
import shlex
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
BASE_SETTINGS = ROOT / "BeiweUITests" / "Fixtures" / "study_settings.json"
PUBLIC_KEY_FIXTURE = HERE / "fixtures" / "fakestudy_public_key.txt"
HOST = "https://fakestudy.invalid"  # never resolves: uploads fail, files stay on the phone (mA114 q1 b)
BUNDLE_ID = "harvard.lab.onnela.beiwe.ios"

# Used only while the fixture file is missing: the UI-test-only key from study_settings.json (its private half is
# in BeiweUITests/Fixtures, NOT the fake-study private key), so data encrypted with it is decryptable only by that pair.
PLACEHOLDER_PUBLIC_KEY = None  # filled lazily from BASE_SETTINGS

SENSOR_FLAGS = ["accelerometer", "gyro", "magnetometer", "devicemotion", "gps", "power_state", "proximity", "reachability"]
DUTY_SENSORS = ["accelerometer", "gyro", "magnetometer", "devicemotion", "gps"]  # the ones with on/off durations
STUDY_LEVEL_KEYS = {"participantConsented", "customApiUrl", "patientId"}  # in overrides, not device_settings

# Sensors need on_duration > 0 to register at all (StudyManager.prepareDataServices); off 0 = always on.
BASELINE = {
    **{flag: True for flag in SENSOR_FLAGS},
    **{f"{s}_on_duration_seconds": 60 for s in DUTY_SENSORS},
    **{f"{s}_off_duration_seconds": 30 for s in DUTY_SENSORS},
    "accelerometer_frequency": 10,
    "gyro_frequency": 10,
    "create_new_data_files_frequency_seconds": 300,
    "upload_data_files_frequency_seconds": 60,  # fails every minute: upload error rows in ios_log
    "check_for_new_surveys_frequency_seconds": 86400,
    "use_gps_fuzzing": False,
}


def knob_sets() -> dict:
    """name -> overrides, each differing from BASELINE in one knob (names for the verifier report)."""
    sets = {"baseline": {}}
    for s in SENSOR_FLAGS:
        sets[f"flag_off_{s}"] = {s: False}
    sets["accel_freq_5"] = {"accelerometer_frequency": 5}
    sets["gyro_freq_20"] = {"gyro_frequency": 20}
    for s in DUTY_SENSORS:
        sets[f"duty_{s}_on_120"] = {f"{s}_on_duration_seconds": 120}
        sets[f"duty_{s}_off_90"] = {f"{s}_off_duration_seconds": 90}
        sets[f"duty_{s}_always_on"] = {f"{s}_off_duration_seconds": 0}
    sets["create_files_120"] = {"create_new_data_files_frequency_seconds": 120}
    sets["upload_freq_30"] = {"upload_data_files_frequency_seconds": 30}
    sets["survey_check_120"] = {"check_for_new_surveys_frequency_seconds": 120}
    sets["gps_fuzz_on"] = {"use_gps_fuzzing": True}
    sets["patient_id_alt"] = {"patientId": "fakealt99"}
    sets["consent_false"] = {"participantConsented": False}
    # Wi-Fi stream (BD11): needs the flag AND the server key; three knobs together, so not one-knob like the rest
    sets["wifi"] = {"wifi": True, "wifi_log_frequency_seconds": 30, "use_anonymized_hashing": True}
    sets["wifi_plain"] = {"wifi": True, "wifi_log_frequency_seconds": 30, "use_anonymized_hashing": False}
    sets["wifi_no_key"] = {"wifi": True, "wifi_log_frequency_seconds": 30}  # flag on, key never received: nothing at all
    return sets


def read_public_key(path=None) -> str:
    """Base64 DER of the public key, as study_settings.json client_public_key holds it."""
    global PLACEHOLDER_PUBLIC_KEY
    p = Path(path) if path else PUBLIC_KEY_FIXTURE
    if p.exists():
        text = p.read_text()
    else:
        if PLACEHOLDER_PUBLIC_KEY is None:
            PLACEHOLDER_PUBLIC_KEY = json.loads(BASE_SETTINGS.read_text())["client_public_key"]
        print(f"studyjson: {p} missing, using the UI-test placeholder key", file=sys.stderr)
        text = PLACEHOLDER_PUBLIC_KEY
    lines = [ln.strip() for ln in text.splitlines() if ln.strip() and not ln.startswith("-----")]
    return "".join(lines)


def merged(overrides: dict) -> tuple:
    """(device_settings, study_level) after applying overrides on BASE_SETTINGS device_settings + BASELINE."""
    base = json.loads(BASE_SETTINGS.read_text())
    device = {**base["device_settings"], **BASELINE}
    study = {}
    for k, v in (overrides or {}).items():
        (study if k in STUDY_LEVEL_KEYS else device)[k] = v
    return device, study


def build_study_json(overrides: dict, patient_id: str, public_key_path=None) -> str:
    base = json.loads(BASE_SETTINGS.read_text())
    device, study_level = merged(overrides)
    settings = copy.deepcopy(base)
    settings.pop("_comment", None)
    settings["client_public_key"] = read_public_key(public_key_path)
    settings["device_settings"] = device
    settings["ios_plist"] = {}  # empty: Firebase is skipped, no crash
    study = {
        "patientId": patient_id,
        "participantConsented": True,
        "customApiUrl": HOST,
        "studySettings": settings,
        "surveys": [],
        "active_surveys": {},
    }
    study.update(study_level)
    return json.dumps(study, separators=(",", ":"))


def verifier_settings(name: str, overrides: dict, patient_id: str, gps_seed=None) -> dict:
    device, study_level = merged(overrides)
    return {
        "set": name,
        "patient_id": study_level.get("patientId", patient_id),
        "participantConsented": study_level.get("participantConsented", True),
        "device_settings": device,
        "gps_seed": gps_seed,  # {"lat":..,"lon":..} of the simulated/known location, or null
    }


def launch_line(study_json: str, password: str) -> str:
    return " ".join([
        "idevicedebug",
        "-e", shlex.quote("BEIWE_UITEST_STUDY_JSON=" + study_json),
        "-e", shlex.quote("BEIWE_UITEST_PASSWORD=" + password),
        "-e", "BEIWE_KEEP_SCREEN_ON=1",
        "run", BUNDLE_ID,
    ])


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--set", default="baseline", dest="set_name")
    ap.add_argument("--patient-id", default="fake0001")
    ap.add_argument("--password", default="uitest")
    ap.add_argument("--key", default=None, help="public key file (default: fixtures/fakestudy_public_key.txt)")
    ap.add_argument("--gps-seed", default=None, help="LAT,LON of the known location (for the fuzz check)")
    ap.add_argument("--out-dir", default=".")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args(argv)
    sets = knob_sets()
    if a.list:
        for name, ov in sets.items():
            print(name, json.dumps(ov))
        return 0
    if a.set_name not in sets:
        print(f"unknown set {a.set_name}; --list shows them", file=sys.stderr)
        return 2
    seed = None
    if a.gps_seed:
        lat, lon = (float(x) for x in a.gps_seed.split(","))
        seed = {"lat": lat, "lon": lon}
    overrides = sets[a.set_name]
    out = Path(a.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    vs = verifier_settings(a.set_name, overrides, a.patient_id, seed)
    js = build_study_json(overrides, vs["patient_id"], a.key)
    (out / "study.json").write_text(js)
    (out / "settings.json").write_text(json.dumps(vs, indent=2))
    print(js)
    print()
    print(launch_line(js, a.password))
    print(f"\nwrote {out / 'study.json'} and {out / 'settings.json'}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
