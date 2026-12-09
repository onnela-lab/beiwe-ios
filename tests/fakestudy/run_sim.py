#!/usr/bin/env python3
"""Fake study end to end on the iOS simulator: seed, run, pull, decrypt, verify.

    python3 -I tests/fakestudy/run_sim.py --set baseline --minutes 3 --out OUT [--sim UDID] [--app Beiwe2.app]

Needs the Debug2 simulator build (Beiwe2 scheme) and the private key from keygen.py. Exit code: verify's, else decrypt's, else the seed-file check's.
Sensors the simulator has no hardware for are forced off (SIM_LACKS) so the verifier does not FAIL "flag on, no files".
Run it only when nothing else uses the simulator; it resets the app container.
"""
import argparse
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import place_seed  # noqa: E402
import studyjson  # noqa: E402

BUNDLE_ID = studyjson.BUNDLE_ID
PASSWORD = "uitest"
SIM_LACKS = ["accelerometer", "gyro", "magnetometer", "devicemotion", "proximity"]
# A straight line north at 4 m/s covers 15 min (3.6 km); the sim stops at the last waypoint.
GPS_PATH = ["42.3601,-71.0589", "42.4101,-71.0589"]
GPS_SPEED = "4"


def sh(*cmd, check=True, **kw):
    return subprocess.run(cmd, check=check, text=True, capture_output=True, **kw)


def simctl(*args, check=True):
    return sh("xcrun", "simctl", *args, check=check)


def keys_dir() -> Path:
    """Keys live in the main checkout's build/fakestudy/keys (untracked); this tree may be a worktree."""
    if os.environ.get("FAKESTUDY_KEYS"):
        return Path(os.environ["FAKESTUDY_KEYS"])
    common = sh("git", "-C", str(HERE), "rev-parse", "--git-common-dir").stdout.strip()
    return (Path(common) if os.path.isabs(common) else HERE / common).resolve().parent / "build" / "fakestudy" / "keys"


def find_app() -> Path:
    """Debug2 simulator product of THIS tree: the DerivedData dir whose info.plist names this workspace."""
    ws = str(studyjson.ROOT / "Beiwe.xcworkspace")
    best = None
    for d in (Path.home() / "Library/Developer/Xcode/DerivedData").glob("Beiwe-*"):
        try:
            if plistlib.loads((d / "info.plist").read_bytes()).get("WorkspacePath") != ws:
                continue
        except (OSError, plistlib.InvalidFileException):
            continue
        app = d / "Build/Products/Debug2-iphonesimulator/Beiwe2.app"
        if app.exists() and (best is None or app.stat().st_mtime > best.stat().st_mtime):
            best = app
    if best is None:
        sys.exit("run_sim: no Debug2 simulator build of this tree in DerivedData; build the Beiwe2 scheme (Debug2) first")
    return best


def run_verify(dec: Path, out: Path, start_ms: int, end_ms: int, decrypt_rc: int = 0):
    """verify.py on the decrypted folder; decrypt_rc != 0 makes it add a FAIL row (shared with run_phone)."""
    return subprocess.run([sys.executable, "-I", str(HERE / "verify.py"), "--dir", str(dec), "--settings",
                           str(out / "settings.json"), "--window", str(start_ms), str(end_ms),
                           "--report", str(out / "verify-report.md"), "--decrypt-rc", str(decrypt_rc)],
                          text=True, capture_output=True)


def combine_exit(*codes: int) -> int:
    """First non-zero code, else 0: any failed step fails the run."""
    return next((c for c in codes if c), 0)


def pick_sim(udid):
    if udid:
        return udid
    out = json.loads(simctl("list", "devices", "booted", "-j").stdout)
    booted = [d["udid"] for ds in out["devices"].values() for d in ds if d["state"] == "Booted"]
    if len(booted) != 1:
        sys.exit(f"run_sim: {len(booted)} booted simulators; pass --sim UDID")
    return booted[0]


def build_overrides(name: str, extra_off, lacks=SIM_LACKS) -> dict:
    sets = studyjson.knob_sets()
    if name not in sets:
        sys.exit(f"run_sim: unknown set {name}; see studyjson.py --list")
    ov = dict(sets[name])
    for flag in list(lacks) + list(extra_off):
        ov[flag] = False
    return ov


def stream_stats(dec: Path, start_ms: int, end_ms: int) -> str:
    """rows / files / rows per minute of the run per stream (the verifier checks rules, this shows volume)."""
    stats = {}
    for f in sorted(dec.glob("*.csv")):
        stream = f.stem.split("_", 1)[1].rsplit("_", 1)[0]
        rows = sum(1 for ln in f.read_text(errors="replace").splitlines()[1:] if re.match(r"^\d{13},", ln))
        files, total = stats.get(stream, (0, 0))
        stats[stream] = (files + 1, total + rows)
    minutes = (end_ms - start_ms) / 60000
    lines = ["", "## rows per stream", "", "| Stream | Files | Rows | Rows per minute of run |", "| - | - | - | - |"]
    for s, (n, r) in sorted(stats.items()):
        lines.append(f"| {s} | {n} | {r} | {r / minutes:.1f} |")
    return "\n".join(lines) + "\n"


def app_data(sim: str) -> Path:
    return Path(simctl("get_app_container", sim, BUNDLE_ID, "data").stdout.strip())


def seed_state_problems(data: Path) -> list:
    """File mode: a consumed seed means seeded once; a leftover seed means the app never read it."""
    docs = data / "Documents"
    out = []
    if (docs / place_seed.SEED_NAME).exists():
        out.append(f"{place_seed.SEED_NAME} still present (app did not consume it)")
    if not (docs / place_seed.CONSUMED_NAME).exists():
        out.append(f"{place_seed.CONSUMED_NAME} missing")
    return out


def db_birth(data: Path):
    """Birth time of the Couchbase file: a reseed deletes and recreates the database, so it changes."""
    dbs = sorted(data.glob("Library/**/*.cblite2/db.sqlite3"))
    return os.stat(dbs[0]).st_birthtime if dbs else None


def data_file_count(data: Path) -> int:
    return sum(1 for sub in ("currentdata", "uploaddata")
               for f in (data / "Library/Application Support" / sub).rglob("*") if f.is_file())


def second_launch_problems(sim: str, out: Path, seconds: int = 25) -> list:
    """Relaunch without the seed file: the database and the collected data must survive, no reseed."""
    data = app_data(sim)
    birth, files = db_birth(data), data_file_count(data)
    env = dict(os.environ, SIMCTL_CHILD_BEIWE_KEEP_SCREEN_ON="1")
    subprocess.run(["xcrun", "simctl", "launch", sim, BUNDLE_ID], check=True, env=env,
                   capture_output=True, text=True)
    time.sleep(seconds)
    simctl("terminate", sim, BUNDLE_ID, check=False)
    # NSLog goes to the unified log; simctl --stderr stays empty
    log = simctl("spawn", sim, "log", "show", "--last", f"{seconds + 10}s", "--predicate",
                 'eventMessage contains "fakestudy seed"', check=False).stdout
    (out / "launch2.log").write_text(log)
    problems = []
    if birth is None:
        problems.append("no Couchbase database found to compare")
    elif db_birth(data) != birth:
        problems.append("database was recreated on the second launch (reseeded)")
    if data_file_count(data) < files:
        problems.append(f"data files dropped from {files} to {data_file_count(data)}")
    if "seeded from" in log:
        problems.append("second launch logged a seed")
    problems += seed_state_problems(data)
    print(f"run_sim: second launch db birth same={db_birth(data) == birth} files {files}->{data_file_count(data)} "
          f"problems={problems}", flush=True)
    return problems


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--set", default="baseline", dest="set_name")
    ap.add_argument("--minutes", type=float, default=3)
    ap.add_argument("--out", required=True)
    ap.add_argument("--sim")
    ap.add_argument("--app")
    ap.add_argument("--patient-id", default="fake0001")
    ap.add_argument("--off", default="", help="more sensor flags to force off, comma separated (e.g. gps,power_state)")
    ap.add_argument("--seed-mode", choices=["env", "file"], default="env",
                    help="env: BEIWE_UITEST_STUDY_JSON at launch (default); file: Documents seed file, then a second-launch check")
    ap.add_argument("--key", help="private key (default: <main checkout>/build/fakestudy/keys/private.pem)")
    a = ap.parse_args(argv)

    out = Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    key = Path(a.key) if a.key else keys_dir() / "private.pem"
    if not key.exists():
        sys.exit(f"run_sim: no private key at {key}; run keygen.py")
    sim = pick_sim(a.sim)
    app = Path(a.app) if a.app else find_app()
    extra_off = [f for f in a.off.split(",") if f]

    overrides = build_overrides(a.set_name, extra_off)
    study = studyjson.build_study_json(overrides, a.patient_id)
    settings = studyjson.verifier_settings(a.set_name, overrides, a.patient_id)
    (out / "study.json").write_text(study)
    (out / "settings.json").write_text(json.dumps(settings, indent=2))
    gps_on = settings["device_settings"]["gps"]
    print(f"run_sim: set={a.set_name} off={sorted(k for k in studyjson.SENSOR_FLAGS if not settings['device_settings'][k])} "
          f"sim={sim} app={app}", flush=True)

    # Fresh container: old files would sit in the run window of the verifier.
    simctl("terminate", sim, BUNDLE_ID, check=False)
    simctl("uninstall", sim, BUNDLE_ID, check=False)
    simctl("install", sim, str(app))
    simctl("privacy", sim, "grant", "location-always", BUNDLE_ID)
    simctl("location", sim, "clear")

    env = dict(os.environ, SIMCTL_CHILD_BEIWE_KEEP_SCREEN_ON="1")
    launch = ["xcrun", "simctl", "launch"]
    if a.seed_mode == "env":
        env.update(SIMCTL_CHILD_BEIWE_UITEST_STUDY_JSON=study, SIMCTL_CHILD_BEIWE_UITEST_PASSWORD=PASSWORD)
    else:
        place_seed.place_sim(place_seed.seed_text(study, PASSWORD), sim)

    start_ms = int(time.time() * 1000)
    subprocess.run(launch + [sim, BUNDLE_ID], check=True, env=env, capture_output=True, text=True)
    if gps_on:
        simctl("location", sim, "start", f"--speed={GPS_SPEED}", *GPS_PATH)

    # Progress every 30 s: the run guard calls 60 s of silence plus idle CPU a hang.
    total = int(a.minutes * 60)
    t0 = time.time()
    while (left := total - (time.time() - t0)) > 0:
        time.sleep(min(30, left))
        print(f"run_sim: {int(time.time() - t0)}s of {total}s", flush=True)
    end_ms = int(time.time() * 1000)

    (out / "window.txt").write_text(f"{start_ms} {end_ms}\n")
    data = app_data(sim)
    simctl("terminate", sim, BUNDLE_ID, check=False)
    if gps_on:
        simctl("location", sim, "clear", check=False)
    pulled = out / "pulled"
    shutil.rmtree(pulled, ignore_errors=True)
    pulled.mkdir()
    for sub in ("currentdata", "uploaddata"):
        src = data / "Library/Application Support" / sub
        if src.is_dir():
            for f in src.rglob("*"):
                if f.is_file():
                    shutil.copy2(f, pulled / f.name)
    print(f"run_sim: pulled {len(list(pulled.iterdir()))} files", flush=True)

    dec = out / "decrypted"
    shutil.rmtree(dec, ignore_errors=True)
    r = subprocess.run([sys.executable, "-I", str(HERE / "decrypt.py"), "--key", str(key), "--in", str(pulled),
                        "--out", str(dec)], text=True, capture_output=True)
    sys.stdout.write(r.stdout[-2000:] + r.stderr[-2000:])
    if r.returncode:
        print("run_sim: decrypt reported bad files (verify still runs, the run fails)", flush=True)
    v = run_verify(dec, out, start_ms, end_ms, r.returncode)
    with open(out / "verify-report.md", "a") as fh:
        fh.write(stream_stats(dec, start_ms, end_ms))
    sys.stdout.write(v.stdout[-6000:] + v.stderr[-2000:])
    print(f"run_sim: verify exit {v.returncode}, report {out / 'verify-report.md'}", flush=True)
    if a.seed_mode == "file":
        problems = second_launch_problems(sim, out)
        for p in problems:
            print(f"run_sim: SEED FILE FAIL: {p}", flush=True)
        print(f"run_sim: seed file check {'FAIL' if problems else 'ok'}", flush=True)
        return combine_exit(v.returncode, r.returncode, 1 if problems else 0)
    return combine_exit(v.returncode, r.returncode)


if __name__ == "__main__":
    sys.exit(main())
