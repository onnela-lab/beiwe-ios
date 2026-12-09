#!/usr/bin/env python3
"""Fake study end to end on a real phone, no debugger attached: seed file, launch, wait, pull, decrypt, verify.

    python3 -I tests/fakestudy/run_phone.py --set baseline --minutes 15 --out OUT [--device NAME]

Needs: the Debug2 app of this tree installed on a registered test device, the developer disk image mounted, the
private key from keygen.py. Exit code: verify's, else decrypt's.
The device name comes from --device or env FAKESTUDY_DEVICE. Its UDID is read at run time from the JSON file named
by env FAKESTUDY_DEVICES_FILE ({"devices": {NAME: {"udid": "..."}}}), never printed or written.
Launch: `idevicedebug --detach` (iOS 16 has no devicectl launch); detach leaves no debugger, so BGTasks can run.
Wi-Fi must be off; the first reachability rows are printed ~75 s in so a "wifi" row is seen early.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import place_seed  # noqa: E402
import run_sim  # noqa: E402
import studyjson  # noqa: E402

BUNDLE_ID = studyjson.BUNDLE_ID
APP_SUPPORT = "Library/Application Support"
PULL_SUBDIRS = ("currentdata", "uploaddata")
EARLY_CHECK_S = 75
BEIWE_ENV = ["-e", "BEIWE_KEEP_SCREEN_ON=1"]  # debug builds keep the screen on; the phone must not lock mid-run


def udid_for(device: str) -> str:
    path = os.environ.get("FAKESTUDY_DEVICES_FILE")
    if not path:
        sys.exit("run_phone: set env FAKESTUDY_DEVICES_FILE to a JSON file with the device UDIDs")
    try:
        with open(path) as fh:
            return json.load(fh)["devices"][device]["udid"]
    except (OSError, ValueError, KeyError):
        sys.exit(f"run_phone: no udid for {device} in {path}")


def afc(udid: str, commands: str, timeout: int = 120) -> str:
    """afcclient exits 0 on errors and spins at stdin EOF: commands on stdin, timeout around it, caller reads the text."""
    return place_seed.run_afc(udid, commands + "quit\n", timeout)


ANSI = re.compile(r"\x1b\[[0-9;]*m")
DATA_NAME = re.compile(r"[A-Za-z0-9]+_[a-z_]+_\d{13}\.csv")


def data_names(listing: str, patient_id: str, since_ms: int = None) -> list:
    """Data file names of this study in an afcclient `ls` text (colour codes and glued prompts stripped).
    The phone may hold old files of other patient ids (earlier UI-test runs); they are left alone, not pulled.
    since_ms: keep only files whose creation time (13-digit ms at the end of the name) is >= it; old files of
    earlier runs of the same patient id would take hours to decrypt (one openssl per line). None = no filter."""
    names = {n for n in DATA_NAME.findall(ANSI.sub("", listing)) if n.startswith(patient_id + "_")}
    if since_ms is not None:
        names = {n for n in names if int(n.rsplit("_", 1)[1][:13]) >= since_ms}
    return sorted(names)


def pull(udid: str, dest: Path, patient_id: str, since_ms: int = None) -> int:
    """Copy this patient's files of currentdata + uploaddata flat into dest (decrypt.py wants one folder).
    since_ms: see data_names; the number of skipped old files is printed."""
    shutil.rmtree(dest, ignore_errors=True)
    dest.mkdir(parents=True)
    for sub in PULL_SUBDIRS:
        base = f"{APP_SUPPORT}/{sub}"
        listing = afc(udid, f'ls "{base}"\n')
        names = data_names(listing, patient_id, since_ms)
        if since_ms is not None:
            skipped = len(data_names(listing, patient_id)) - len(names)
            print(f"run_phone: {sub}: since {since_ms}: {skipped} old files skipped", flush=True)
        if not names:
            continue
        sd = dest.parent / f"{dest.name}_{sub}"
        shutil.rmtree(sd, ignore_errors=True)
        sd.mkdir()
        afc(udid, "".join(f'get "{base}/{nm}" {sd}/{nm}\n' for nm in names), timeout=170)
        for f in sd.iterdir():
            shutil.copy2(f, dest / f.name)
    return len(list(dest.iterdir()))


def reachability_rows(dec: Path, limit: int = 6) -> list:
    rows = []
    for f in sorted(dec.glob("*reachability*.csv")):
        rows += f.read_text(errors="replace").splitlines()[1:]
    return rows[:limit]


def offline_errors(dec: Path) -> int:
    """NSURLError -1009 rows in the ios_log files. A "wifi" reachability row alone proves nothing: the app writes
    "wifi" whenever the path is not expensive, so a phone with no network at all writes it too."""
    n = 0
    for f in dec.glob("*ios_log*.csv"):
        n += f.read_text(errors="replace").count("The Internet connection appears to be offline")
    return n


def decrypt(key: Path, pulled: Path, dec: Path):
    return subprocess.run([sys.executable, "-I", str(HERE / "decrypt.py"), "--key", str(key), "--in", str(pulled),
                           "--out", str(dec)], text=True, capture_output=True)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--set", default="baseline", dest="set_name")
    ap.add_argument("--minutes", type=float, default=15)
    ap.add_argument("--out", required=True)
    ap.add_argument("--device", default=os.environ.get("FAKESTUDY_DEVICE"),
                    help="device name in the devices file (default: env FAKESTUDY_DEVICE)")
    ap.add_argument("--patient-id", default="fake0001")
    ap.add_argument("--off", default="", help="sensor flags to force off, comma separated")
    ap.add_argument("--key", help="private key (default: <main checkout>/build/fakestudy/keys/private.pem)")
    a = ap.parse_args(argv)
    if not a.device:
        sys.exit("run_phone: no device; pass --device NAME or set env FAKESTUDY_DEVICE")

    out = Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    key = Path(a.key) if a.key else run_sim.keys_dir() / "private.pem"
    if not key.exists():
        sys.exit(f"run_phone: no private key at {key}; run keygen.py")
    udid = udid_for(a.device)

    overrides = run_sim.build_overrides(a.set_name, [f for f in a.off.split(",") if f], lacks=[])
    study = studyjson.build_study_json(overrides, a.patient_id)
    settings = studyjson.verifier_settings(a.set_name, overrides, a.patient_id)
    (out / "study.json").write_text(study)
    (out / "settings.json").write_text(json.dumps(settings, indent=2))
    seed = out / place_seed.SEED_NAME
    seed.write_text(place_seed.seed_text(study, run_sim.PASSWORD))
    off = sorted(k for k in studyjson.SENSOR_FLAGS if not settings["device_settings"][k])
    print(f"run_phone: set={a.set_name} off={off} device={a.device}", flush=True)

    # Old data would sit in the verifier window; a fresh app has none. Report instead of deleting.
    cur = ANSI.sub("", afc(udid, f'ls "{APP_SUPPORT}/currentdata"\n'))
    up = ANSI.sub("", afc(udid, f'ls "{APP_SUPPORT}/uploaddata"\n'))
    print(f"run_phone: before: currentdata {len(DATA_NAME.findall(cur))} files, uploaddata "
          f"{len(DATA_NAME.findall(up))} files, of this patient {len(data_names(cur + up, a.patient_id))} "
          "(others are left alone and not pulled)", flush=True)

    if place_seed.run_phone(udid, seed):
        print("run_phone: seed not placed; stop", flush=True)
        return 2

    start_ms = int(time.time() * 1000)
    r = subprocess.run(["idevicedebug", "-u", udid, "--detach", *BEIWE_ENV, "run", BUNDLE_ID],
                       text=True, capture_output=True, timeout=120)
    (out / "launch.txt").write_text(r.stdout + r.stderr)
    print(f"run_phone: launched rc={r.returncode} at {start_ms}", flush=True)
    if r.returncode:
        print("run_phone: launch failed (locked phone? disk image?)", flush=True)
        return 3

    total = int(a.minutes * 60)
    t0 = time.time()
    early_done = False
    while (left := total - (time.time() - t0)) > 0:
        time.sleep(min(30, left))
        el = int(time.time() - t0)
        print(f"run_phone: {el}s of {total}s", flush=True)
        if not early_done and el >= EARLY_CHECK_S:
            early_done = True
            early = out / "early"
            n = pull(udid, early / "pulled", a.patient_id, start_ms)
            ed = decrypt(key, early / "pulled", early / "decrypted")
            print(f"run_phone: early pull {n} files, decrypt exit {ed.returncode}; first reachability rows:", flush=True)
            for row in reachability_rows(early / "decrypted"):
                print(f"  {row}", flush=True)
            print(f"run_phone: 'offline' errors in the log so far: {offline_errors(early / 'decrypted')} "
                  "(>0 with a 'wifi' row = Wi-Fi off, no cellular)", flush=True)
    end_ms = int(time.time() * 1000)
    (out / "window.txt").write_text(f"{start_ms} {end_ms}\n")

    subprocess.run(["idevicedebug", "-u", udid, "kill", BUNDLE_ID], text=True, capture_output=True, timeout=60)
    docs = afc(udid, "ls Documents\n")
    (out / "afc-documents-after.txt").write_text(docs)
    consumed = place_seed.CONSUMED_NAME in docs and place_seed.SEED_NAME not in docs  # not substrings of each other
    print(f"run_phone: seed consumed={consumed}", flush=True)

    pulled = out / "pulled"
    n = pull(udid, pulled, a.patient_id, start_ms)
    print(f"run_phone: pulled {n} files", flush=True)
    dec = out / "decrypted"
    shutil.rmtree(dec, ignore_errors=True)
    d = decrypt(key, pulled, dec)
    sys.stdout.write(d.stdout[-2000:] + d.stderr[-2000:])
    v = run_sim.run_verify(dec, out, start_ms, end_ms, d.returncode)
    with open(out / "verify-report.md", "a") as fh:
        fh.write(run_sim.stream_stats(dec, start_ms, end_ms))
    sys.stdout.write(v.stdout[-6000:] + v.stderr[-2000:])
    print(f"run_phone: decrypt exit {d.returncode}, verify exit {v.returncode}, report {out / 'verify-report.md'}",
          flush=True)
    return run_sim.combine_exit(v.returncode, d.returncode)


if __name__ == "__main__":
    sys.exit(main())
