#!/usr/bin/env python3
"""Put the fake-study seed file in the Debug2 app's Documents folder (mFS4): no debugger, so BGTasks run.

    python3 -I tests/fakestudy/place_seed.py --target sim   --settings baseline [--udid SIM] [--out DIR]
    python3 -I tests/fakestudy/place_seed.py --target phone --settings baseline --udid PHONE_UDID [--out DIR] [--run]

The app (Debug2 only) reads Documents/beiwe_fakestudy_seed.json at launch, seeds once, renames it to
beiwe_fakestudy_seed.consumed.json. File = {"study": <Study JSON>, "password": "..."}.
sim: the app must be installed; copies into its data container. phone: prints the afcclient command and
runs nothing unless --run (mFS5; afcclient exits 0 on errors and spins at stdin EOF, so the run feeds
commands on stdin, wraps timeout and checks the file listing).
"""
import argparse
import json
import shlex
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import studyjson  # noqa: E402

BUNDLE_ID = studyjson.BUNDLE_ID
SEED_NAME = "beiwe_fakestudy_seed.json"
CONSUMED_NAME = "beiwe_fakestudy_seed.consumed.json"
DEFAULT_PASSWORD = "uitest"


def seed_text(study_json: str, password: str = DEFAULT_PASSWORD) -> str:
    """study_json is already a JSON string (studyjson.build_study_json); embed it as an object, not a string."""
    return json.dumps({"study": json.loads(study_json), "password": password})


def sim_documents(udid: str = "booted") -> Path:
    r = subprocess.run(["xcrun", "simctl", "get_app_container", udid, BUNDLE_ID, "data"],
                       text=True, capture_output=True)
    if r.returncode:
        sys.exit(f"place_seed: app not installed on simulator {udid}: {r.stderr.strip()}")
    return Path(r.stdout.strip()) / "Documents"


def place_sim(text: str, udid: str = "booted", docs: Path = None) -> Path:
    docs = docs or sim_documents(udid)
    docs.mkdir(parents=True, exist_ok=True)
    (docs / CONSUMED_NAME).unlink(missing_ok=True)  # a leftover consumed file would hide a failed rename
    dest = docs / SEED_NAME
    dest.write_text(text)
    return dest


def afc_commands(local: Path) -> str:
    """Documents is a folder inside the --container root; commands arrive on stdin.
    mFS5: a phone whose app never made Documents has no such folder (put would fail), so mkdir first."""
    return f"mkdir Documents\nput {local} Documents/{SEED_NAME}\nls Documents\nquit\n"


def phone_command(udid: str) -> list:
    return ["timeout", "60", "afcclient", "-u", udid, "--container", BUNDLE_ID]


def phone_shell_line(udid: str, local: Path) -> str:
    cmd = " ".join(shlex.quote(c) for c in phone_command(udid))
    return f"printf {shlex.quote(afc_commands(local))} | {cmd}"


def run_afc(udid: str, commands: str, timeout: int = 60) -> str:
    """macOS has no `timeout` binary (the shell helper is a function, invisible to subprocess): the kill comes from
    subprocess. A timed-out afcclient still returns what it printed."""
    try:
        r = subprocess.run(phone_command(udid)[2:], input=commands, text=True, capture_output=True, timeout=timeout)
        return r.stdout + r.stderr
    except subprocess.TimeoutExpired as e:
        return "".join(x.decode(errors="replace") if isinstance(x, bytes) else (x or "") for x in (e.stdout, e.stderr))


def run_phone(udid: str, local: Path) -> int:
    """afcclient exit codes mean nothing: read the listing."""
    out = run_afc(udid, afc_commands(local))
    sys.stdout.write(out)
    if SEED_NAME not in out:
        print(f"place_seed: {SEED_NAME} not in the Documents listing; seed not placed", file=sys.stderr)
        return 1
    return 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--target", choices=["sim", "phone"], required=True)
    ap.add_argument("--settings", default="baseline", help="knob set name (studyjson.py --list)")
    ap.add_argument("--udid")
    ap.add_argument("--out", help="folder for the local copy of the seed file (default: a temp folder)")
    ap.add_argument("--patient-id", default="fake0001")
    ap.add_argument("--password", default=DEFAULT_PASSWORD)
    ap.add_argument("--off", default="", help="more sensor flags to force off, comma separated")
    ap.add_argument("--run", action="store_true", help="phone: run afcclient (default: print the command only)")
    a = ap.parse_args(argv)
    if a.target == "phone" and not a.udid:
        sys.exit("place_seed: --udid is required for --target phone")

    import run_sim  # lazy: run_sim imports this module
    lacks = run_sim.SIM_LACKS if a.target == "sim" else []
    overrides = run_sim.build_overrides(a.settings, [f for f in a.off.split(",") if f], lacks)
    text = seed_text(studyjson.build_study_json(overrides, a.patient_id), a.password)
    out = Path(a.out) if a.out else Path(tempfile.mkdtemp(prefix="fakestudy-seed-"))
    out.mkdir(parents=True, exist_ok=True)
    local = out / SEED_NAME
    local.write_text(text)
    (out / "settings.json").write_text(json.dumps(
        studyjson.verifier_settings(a.settings, overrides, a.patient_id), indent=2))
    if a.target == "sim":
        dest = place_sim(text, a.udid or "booted")
        print(f"place_seed: wrote {dest}")
        return 0
    print(f"place_seed: seed file {local}")
    print(phone_shell_line(a.udid, local))
    return run_phone(a.udid, local) if a.run else 0


if __name__ == "__main__":
    sys.exit(main())
