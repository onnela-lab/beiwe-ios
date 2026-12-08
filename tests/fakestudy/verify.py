"""Verify a folder of decrypted phone data files against the study settings.

    python3 -I tests/fakestudy/verify.py --dir DECRYPTED --settings settings.json --window START_MS END_MS [--report out.md]

Exit 0 only when nothing FAILs. Files: <patient>_<type>_<ms>.csv, survey files <patient>_surveyX_<id>_<ms>.csv, the
header as first line. Backend row rules mirrored: beiwe-backend libs/file_processing/utility_functions_simple.py
(clean_java_timecode), endpoints/mobile_endpoints.py (upload file-name rules).
"""
import argparse
import json
import math
import re
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))  # python -I drops the script dir from sys.path
from reference_headers import NO_TIMESTAMP_STREAMS, REFERENCE_HEADERS, columns

PASS, FAIL, NOCHECK, BD10 = "PASS", "FAIL", "not-checked", "known-BD10"

EARLIEST_TIMESTAMP_S = 1406851200  # backend EARLIEST_POSSIBLE_DATA_TIMESTAMP
LATEST_DAYS = 90
ALLOWED_EXTENSIONS = {"csv", "json", "mp4", "wav", "txt", "jpg"}  # mobile_endpoints.py ALLOWED_EXTENSIONS

# Tolerances (values marked "mine" are my own choices, not from the design notes).
DUTY_UP_S = 10.0  # report: +10 s (the 10 s timer tick)
DUTY_DOWN_S = 2.0  # mine: a toggle never fires early, 2 s for clock jitter
RATE_TOL = 0.20  # mine: measured rate within 20 % of configured Hz
RATE_MIN_ROWS = 5
WINDOW_SLACK_MS = 2000  # mine: phone vs host clock
CACHE_ROWS = 101  # Constants.swift *_CACHE_SIZE 100: files are created at the first flush, after >100 rows
FIRST_ROW_LAG_S = 1.0  # mine: ios_log / event streams create the file at the first write

# stream -> (setting flag, event prefix in ios_log, setting holding the Hz, default / fixed Hz)
SENSORS = {
    "accel": ("accelerometer", "accel", "accelerometer_frequency", 10),
    "gyro": ("gyro", "gyro", "gyro_frequency", 10),
    "magnetometer": ("magnetometer", "magnetometer", None, 10),
    "devicemotion": ("devicemotion", "devicemotion", None, 10),
}
DUTY = dict(SENSORS, gps=("gps", "gps", None, None))
FLAGS = {**{k: v[0] for k, v in DUTY.items()}, "powerState": "power_state", "proximity": "proximity",
         "reachability": "reachability"}
CSV_STREAMS = ["ios_log", "accel", "gyro", "magnetometer", "devicemotion", "gps", "powerState", "proximity",
               "reachability", "surveyTimings", "surveyAnswers"]
POWER_EVENTS = {"Charging", "Full", "Unplugged", "PowerUnknown", "Locked", "Unlocked"}
PROXIMITY_EVENTS = {"NearUser", "NotNearUser"}
REACHABILITY_EVENTS = {"cellular", "wifi"}
# Free-text msg with commas / newlines (bugs-R1a.md BD10). survey_download error rows (StudyManager.swift:639-644) carry
# the same unescaped Alamofire error text; seen on the .invalid host in a simulator run. Only the known message
# starts are accepted (StudyManagerLogic.uploadAttemptOutcome, StudyManager.swift): other text stays a FAIL.
# Delete this rule when BD10 is fixed.
BD10_EVENTS = {"upload error": "upload ERROR: Optional(Error Domain=NSURLErrorDomain",
               "survey_download": "download surveys - error"}

NAME_RE = re.compile(r"^(?P<patient>[^_]+)_(?P<type>ios_log|[A-Za-z0-9]+)(?:_(?P<sid>[^_]+))?_(?P<ms>\d+)\.(?P<ext>[A-Za-z0-9]+)$")


class Report:
    def __init__(self):
        self.rows = []

    def add(self, stream, check, status, detail=""):
        self.rows.append((stream, check, status, detail))

    @property
    def failed(self):
        return any(r[2] == FAIL for r in self.rows)

    def markdown(self, title="fake-study verify"):
        counts = {s: sum(1 for r in self.rows if r[2] == s) for s in (PASS, FAIL, NOCHECK, BD10)}
        out = [f"# {title}", "", " / ".join(f"{k}: {v}" for k, v in counts.items()), "",
               "| Stream | Check | Result | Detail |", "| - | - | - | - |"]
        for stream, check, status, detail in self.rows:
            out.append(f"| {stream} | {check} | {status} | {detail.replace('|', '/').replace(chr(10), ' ')} |")
        return "\n".join(out) + "\n"


class DataFile:
    def __init__(self, path, patient, stype, sid, ms):
        self.path, self.patient, self.stype, self.sid, self.name_ms = path, patient, stype, sid, ms
        self.header = ""
        self.rows = []  # logical rows: str (ios_log rows may hold newlines)
        self.merged = 0  # continuation lines joined into the row before them


def parse_files(directory: Path, report: Report):
    files = []
    for p in sorted(directory.iterdir()):
        if p.is_dir() or p.name.endswith(".notes.json"):
            continue
        m = NAME_RE.match(p.name)
        if not m:
            report.add("(files)", "filename-rules", FAIL, f"{p.name}: not <patient>_<type>[_<id>]_<ms>.<ext>")
            continue
        stype = m["type"]
        if stype in ("surveyTimings", "surveyAnswers"):
            if not m["sid"]:
                report.add(stype, "filename-rules", FAIL, f"{p.name}: no survey id")
                continue
        elif m["sid"]:
            report.add("(files)", "filename-rules", FAIL, f"{p.name}: unexpected extra name part")
            continue
        if stype not in REFERENCE_HEADERS:
            if stype == "voiceRecording":
                report.add(stype, "all", NOCHECK, f"{p.name}: audio file, not csv")
            else:
                report.add("(files)", "filename-rules", FAIL, f"{p.name}: unknown stream type {stype}")
            continue
        f = DataFile(p, m["patient"], stype, m["sid"], int(m["ms"]))
        read_rows(f, p.read_text(errors="replace"))
        files.append(f)
    return files


def read_rows(f: DataFile, text: str):
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    lines = [ln[:-1] if ln.endswith("\r") else ln for ln in lines]
    if not lines:
        return
    f.header = lines[0]
    for ln in lines[1:]:
        if f.stype == "ios_log" and f.rows and not re.match(r"^\d{13},", ln):
            f.rows[-1] += "\n" + ln  # free text with a newline continues the previous row
            f.merged += 1
            continue
        f.rows.append(ln)


def is_bd10(f, row):
    if f.stype != "ios_log":
        return False
    p = row.split(",", 5)
    return len(p) > 5 and p[4] in BD10_EVENTS and p[5].startswith(BD10_EVENTS[p[4]])


def check_stream_files(report, stream, fs, patient_id, window, now_s, slack_ms):
    """header, columns, filename rules, timestamps, monotonic: every file of a stream."""
    header_bad, cols_bad, bd10_cols, name_bad = [], [], 0, []
    fmt_bad, win_bad, mono_bad, backend_bad = [], [], [], []
    want_cols = columns(stream)
    latest_s = now_s + LATEST_DAYS * 86400
    start, end = window
    for f in fs:
        if f.header != REFERENCE_HEADERS[stream]:
            header_bad.append(f"{f.path.name}: {f.header!r}")
        if patient_id and f.patient != patient_id:
            name_bad.append(f"{f.path.name}: patient {f.patient} != {patient_id}")
        if len(str(f.name_ms)) != 13:
            name_bad.append(f"{f.path.name}: file-name time not 13 digits")
        prev = None
        for i, row in enumerate(f.rows, start=2):
            fields = row.split(",")
            if len(fields) != want_cols:
                if is_bd10(f, row):
                    bd10_cols += 1
                else:
                    cols_bad.append(f"{f.path.name}:{i} has {len(fields)}")
            if stream in NO_TIMESTAMP_STREAMS:
                continue
            ts = fields[0]
            if not (ts.isascii() and ts.isdigit()):
                fmt_bad.append(f"{f.path.name}:{i} {ts[:20]!r} not digits")
                continue
            if len(ts) != 13:
                fmt_bad.append(f"{f.path.name}:{i} {ts} has {len(ts)} digits (ms wants 13; seconds?)")
            code = int(ts[:10])
            if code < EARLIEST_TIMESTAMP_S or code > latest_s:
                backend_bad.append(f"{f.path.name}:{i} {ts} backend would drop it")
            t = int(ts)
            if len(ts) == 13 and not (start - slack_ms <= t <= end + slack_ms):
                win_bad.append(f"{f.path.name}:{i} {t} outside window")
            if prev is not None and t < prev:
                mono_bad.append(f"{f.path.name}:{i} {t} < {prev}")
            prev = t

    def put(check, bad, ok="all files"):
        if bad:
            report.add(stream, check, FAIL, f"{len(bad)} bad; first: {bad[0]}")
        else:
            report.add(stream, check, PASS, ok)

    put("header", header_bad)
    put("filename-rules", name_bad)
    if cols_bad:
        report.add(stream, "columns", FAIL, f"{len(cols_bad)} bad rows (want {want_cols}); first: {cols_bad[0]}")
    elif bd10_cols:
        report.add(stream, "columns", BD10, f"{bd10_cols} error rows with free text (BD10), rest {want_cols} columns")
    else:
        report.add(stream, "columns", PASS, f"all rows {want_cols} columns")
    if stream in NO_TIMESTAMP_STREAMS:
        for c in ("ts-format", "ts-window", "monotonic", "backend-rows"):
            report.add(stream, c, NOCHECK, "stream has no timestamp column")
        return
    put("ts-format", fmt_bad)
    put("backend-rows", backend_bad, "timecode in [2014-08-01, now+90d]")
    put("ts-window", win_bad)
    put("monotonic", mono_bad)


def stream_ts(fs):
    out = []
    for f in sorted(fs, key=lambda x: x.name_ms):
        for row in f.rows:
            ts = row.split(",", 1)[0]
            if ts.isascii() and ts.isdigit():
                out.append(int(ts))
    return out


def check_filename_time(report, stream, fs, hz):
    """Files are created at the first write; sensor rows are cached (>100) before the first flush."""
    bad = []
    for f in fs:
        first = next((int(r.split(",", 1)[0]) for r in f.rows if r.split(",", 1)[0].isdigit()), None)
        if first is None:
            continue
        lead = f.name_ms - first
        if stream in SENSORS:
            up, down = (CACHE_ROWS / hz + FIRST_ROW_LAG_S) * 1000, 1000 / hz + 1
        elif stream == "gps":
            up, down = None, 1000  # fixes arrive irregularly: only a file older than its first row is wrong
        else:
            up, down = FIRST_ROW_LAG_S * 1000, 1000
        if lead < -down or (up is not None and lead > up):
            bad.append(f"{f.path.name}: file time - first row = {lead} ms")
    if bad:
        report.add(stream, "filename-time", FAIL, f"{len(bad)} bad; first: {bad[0]}")
    else:
        report.add(stream, "filename-time", PASS,
                   "within first-write lag" + (" (sensor rows cached up to 101 before the first write)" if stream in SENSORS else ""))


def duty_windows(log_events, prefix):
    """[(on_ms, off_ms or None)] from ios_log <prefix>_on/_off events (repeat on = ignored)."""
    wins, on = [], None
    for ts, ev in log_events:
        if ev == prefix + "_on" and on is None:
            on = ts
        elif ev == prefix + "_off" and on is not None:
            wins.append((on, ts))
            on = None
    if on is not None:
        wins.append((on, None))
    return wins


def check_rate(report, stream, fs, wins, hz, end_ms):
    """Rate from the rows' own timestamps inside each on-window (cache loss at the tail does not matter)."""
    ts = stream_ts(fs)
    rates, short = [], 0
    for on, off in wins:
        rows = [t for t in ts if on - 1000 <= t <= (off if off is not None else end_ms) + 1000]
        span = (rows[-1] - rows[0]) / 1000 if rows else 0
        if len(rows) < RATE_MIN_ROWS or span <= 0:
            short += 1
            continue
        rates.append(((len(rows) - 1) / span, on))
    if not wins:
        report.add(stream, "rate", NOCHECK, "no on-windows in ios_log")
    elif not rates:
        if not ts:
            report.add(stream, "rate", FAIL, "no rows in any on-window")
        else:
            report.add(stream, "rate", NOCHECK, f"{short} on-windows too short (<{RATE_MIN_ROWS} rows)")
    else:
        bad = [f"{r:.2f} Hz at {on}" for r, on in rates if abs(r - hz) > RATE_TOL * hz]
        if bad:
            report.add(stream, "rate", FAIL,
                       f"want {hz:g} Hz +-{int(RATE_TOL * 100)}%; {len(bad)}/{len(rates)} windows off; first: {bad[0]}")
        else:
            mean = sum(r for r, _ in rates) / len(rates)
            report.add(stream, "rate", PASS, f"mean {mean:.2f} Hz vs {hz:g} in {len(rates)} on-windows ({short} too short)")


def check_duty(report, stream, wins, on_s, off_s, window_s):
    if on_s is None or on_s <= 0:
        report.add(stream, "duty", NOCHECK, "on duration not > 0: sensor is not registered")
        return
    bad = []
    closed = [w for w in wins if w[1] is not None]
    for on, off in closed:
        gap = (off - on) / 1000
        if not (on_s - DUTY_DOWN_S <= gap <= on_s + DUTY_UP_S):
            bad.append(f"on {gap:.1f}s want {on_s}")
    if off_s == 0:  # always on: no off events
        if closed:
            bad.append(f"{len(closed)} off events but off duration is 0 (always on)")
        report.add(stream, "duty", FAIL if bad else PASS, bad[0] if bad else "always on: no off events")
        return
    for (_, off), (on2, _) in zip(closed, wins[1:]):
        gap = (on2 - off) / 1000
        if not (off_s - DUTY_DOWN_S <= gap <= off_s + DUTY_UP_S):
            bad.append(f"off {gap:.1f}s want {off_s}")
    if bad:
        report.add(stream, "duty", FAIL, f"{len(bad)} bad gaps; first: {bad[0]}")
    elif not closed:
        if window_s >= on_s + off_s + 20:
            report.add(stream, "duty", FAIL, f"no toggle in {window_s:.0f}s run (on {on_s} off {off_s})")
        else:
            report.add(stream, "duty", NOCHECK, f"run {window_s:.0f}s too short for on {on_s} + off {off_s}")
    else:
        report.add(stream, "duty", PASS, f"{len(closed)} on-windows of {on_s}s, off {off_s}s (+{DUTY_UP_S:.0f}s tolerance)")


def check_rotation(report, stream, fs, freq_s, window_s, continuous):
    n = len(fs)
    hi = math.ceil(window_s / freq_s) + 2
    lo = max(1, math.floor(window_s / freq_s) - 1) if continuous else 1
    if n < lo or n > hi:
        report.add(stream, "rotation", FAIL, f"{n} files; want {lo}..{hi} (window {window_s:.0f}s, rotate every {freq_s}s)")
    else:
        report.add(stream, "rotation", PASS,
                   f"{n} files within {lo}..{hi}" + ("" if continuous else " (not continuous: upper bound only)"))


def _is_float(x):
    try:
        float(x)
        return True
    except ValueError:
        return False


def event_values(report, stream, fs, allowed):
    rows = [row.split(",") for f in fs for row in f.rows]
    bad = [r for r in rows if len(r) > 1 and r[1] not in allowed]
    if bad:
        report.add(stream, "values", FAIL, f"{len(bad)} unknown values; first: {','.join(bad[0])[:60]}")
    else:
        report.add(stream, "values", PASS, f"only {sorted(allowed)}")
    if stream == "powerState":
        badl = [r[2] for r in rows if len(r) == 3 and not _is_float(r[2])]
        report.add(stream, "level", FAIL if badl else PASS, f"non-numeric level {badl[0]!r}" if badl else "numeric")


def check_reachability_first(report, fs, ios_events):
    on = [ts for ts, ev in ios_events if ev == "reachability_on"]
    first = min((int(r.split(",")[0]) for f in fs for r in f.rows if r.split(",")[0].isdigit()), default=None)
    if first is None:
        report.add("reachability", "first_run", FAIL, "no reachability rows at all")
    elif not on:
        report.add("reachability", "first_run", NOCHECK, "no reachability_on in ios_log")
    elif first - on[0] > 10_000:
        report.add("reachability", "first_run", FAIL, f"first row {(first - on[0]) / 1000:.1f}s after reachability_on")
    else:
        report.add("reachability", "first_run", PASS, "first row at start")


def check_gps(report, fs, settings):
    bad, rows = [], []
    for f in fs:
        for i, row in enumerate(f.rows, start=2):
            p = row.split(",")
            if len(p) != 5 or not all(_is_float(x) for x in p[1:]):
                bad.append(f"{f.path.name}:{i} non-numeric")
                continue
            lat, lon = float(p[1]), float(p[2])
            if not (-90 <= lat <= 90 and -180 <= lon <= 180):
                bad.append(f"{f.path.name}:{i} lat/lon {lat},{lon} out of range")
            rows.append((lat, lon))
    report.add("gps", "ranges", FAIL if bad else PASS, bad[0] if bad else "lat -90..90, lon -180..180, numeric")
    seed = settings.get("gps_seed")
    if not seed:
        report.add("gps", "fuzz", NOCHECK, "no gps_seed in settings: known location unknown")
        return
    if not rows:
        report.add("gps", "fuzz", NOCHECK, "no gps rows")
        return
    fuzz = bool(settings["device_settings"].get("use_gps_fuzzing"))
    equal = [abs(a - seed["lat"]) < 1e-6 and abs(b - seed["lon"]) < 1e-6 for a, b in rows]
    near = [abs(a - seed["lat"]) < 0.001 and abs(b - seed["lon"]) < 0.001 for a, b in rows]
    if fuzz:
        n = sum(equal)
        report.add("gps", "fuzz", FAIL if n else PASS, f"{n} rows equal the seed with fuzzing on" if n else "no row equals the seed point")
    else:
        away = near.count(False)
        report.add("gps", "fuzz", FAIL if away else PASS, f"{away} rows away from seed with fuzzing off" if away else "rows at the seed point (fuzz off)")


def verify(directory, settings, window, now_s=None, slack_ms=WINDOW_SLACK_MS, decrypt_rc=0):
    now_s = time.time() if now_s is None else now_s
    report = Report()
    if decrypt_rc:  # a wholly undecryptable file leaves no output file, so the folder alone cannot show the loss
        report.add("(files)", "decrypt", FAIL, f"decrypt.py exit {decrypt_rc}: some files could not be decrypted")
    ds = settings["device_settings"]
    patient_id = settings.get("patient_id")
    start, end = window
    window_s = (end - start) / 1000
    files = parse_files(Path(directory), report)
    by = {s: [f for f in files if f.stype == s] for s in CSV_STREAMS}
    ios_events = []
    for f in by["ios_log"]:
        for row in f.rows:
            p = row.split(",", 5)
            if len(p) > 4 and p[0].isdigit():
                ios_events.append((int(p[0]), p[4]))
    ios_events.sort()
    consented = settings.get("participantConsented", True)

    for stream in CSV_STREAMS:
        fs = by[stream]
        flag = FLAGS.get(stream)
        if stream.startswith("survey"):  # present only when a survey was taken
            if not fs:
                report.add(stream, "enabled", NOCHECK, "no survey in this run")
                continue
        elif stream != "ios_log":
            if not consented:
                report.add(stream, "enabled", NOCHECK, "participantConsented false: behavior not specified yet")
                continue
            if not ds.get(flag):
                report.add(stream, "enabled", FAIL if fs else PASS, f"flag off but {len(fs)} files" if fs else "flag off, no files")
                continue
        if not fs:
            if stream in ("powerState", "proximity"):
                report.add(stream, "enabled", NOCHECK, "on-change stream: no change in the run is legal")
            else:
                report.add(stream, "enabled", FAIL, "flag on, no files")
            continue
        report.add(stream, "enabled", PASS, f"{len(fs)} files")
        hz = None
        if stream in SENSORS:
            _, _, key, default = SENSORS[stream]
            hz = float(ds.get(key, default)) if key else float(default)
        check_stream_files(report, stream, fs, patient_id, (start, end), now_s, slack_ms)
        if stream not in NO_TIMESTAMP_STREAMS:
            check_filename_time(report, stream, fs, hz)
        if not stream.startswith("survey"):
            off_s = ds.get(f"{flag}_off_duration_seconds", 300) if stream in DUTY else 0
            check_rotation(report, stream, fs, ds.get("create_new_data_files_frequency_seconds", 900), window_s,
                           continuous=stream == "ios_log" or (stream in DUTY and off_s == 0))
        if stream in DUTY:
            if not by["ios_log"]:
                report.add(stream, "duty", NOCHECK, "no ios_log")
                if stream in SENSORS:
                    report.add(stream, "rate", NOCHECK, "no ios_log: on-windows unknown")
            else:
                wins = duty_windows(ios_events, DUTY[stream][1])
                check_duty(report, stream, wins, ds.get(f"{flag}_on_duration_seconds"),
                           ds.get(f"{flag}_off_duration_seconds", 300), window_s)
                if stream in SENSORS:
                    check_rate(report, stream, fs, wins, hz, end)
        if stream == "powerState":
            event_values(report, stream, fs, POWER_EVENTS)
        elif stream == "proximity":
            event_values(report, stream, fs, PROXIMITY_EVENTS)
        elif stream == "reachability":
            event_values(report, stream, fs, REACHABILITY_EVENTS)
            check_reachability_first(report, fs, ios_events)
        elif stream == "gps":
            check_gps(report, fs, settings)
    if by["ios_log"]:
        n = sum(1 for f in by["ios_log"] for r in f.rows if is_bd10(f, r))
        merged = sum(f.merged for f in by["ios_log"])  # any non-timestamp line is joined, so show how many
        report.add("ios_log", "upload errors", BD10 if n else NOCHECK,
                   f"{n} 'upload error' rows (expected with the .invalid host; BD10 free text); "
                   f"{merged} continuation lines merged into rows" if n else "no upload error rows")
    return report


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dir", required=True)
    ap.add_argument("--settings", required=True)
    ap.add_argument("--window", required=True, nargs=2, type=int, metavar=("START_MS", "END_MS"))
    ap.add_argument("--report")
    ap.add_argument("--slack-ms", type=int, default=WINDOW_SLACK_MS)
    ap.add_argument("--decrypt-rc", type=int, default=0, help="exit code of decrypt.py; non-zero = FAIL row")
    a = ap.parse_args(argv)
    settings = json.loads(Path(a.settings).read_text())
    rep = verify(a.dir, settings, tuple(a.window), slack_ms=a.slack_ms, decrypt_rc=a.decrypt_rc)
    md = rep.markdown(f"fake-study verify: {settings.get('set', '?')}")
    if a.report:
        Path(a.report).write_text(md)
    print(md)
    return 1 if rep.failed else 0


if __name__ == "__main__":
    sys.exit(main())
