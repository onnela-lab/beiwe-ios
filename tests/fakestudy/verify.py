"""Verify a folder of decrypted phone data files against the study settings (design: mFS0 report section 8).

    python3 -I tests/fakestudy/verify.py --dir DECRYPTED --settings settings.json --window START_MS END_MS [--report out.md] [--steps steps.tsv]

Exit 0 only when nothing FAILs. Files: <patient>_<type>_<ms>.csv, survey files <patient>_surveyX_<id>_<ms>.csv, the
header as first line. Backend row rules mirrored: beiwe-backend libs/file_processing/utility_functions_simple.py
(clean_java_timecode), endpoints/mobile_endpoints.py (upload file-name rules).
"""
import argparse
import base64
import binascii
import json
import math
import re
import sys
import time
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))  # python -I drops the script dir from sys.path
from reference_headers import NO_TIMESTAMP_STREAMS, REFERENCE_HEADERS

PASS, FAIL, NOCHECK, BD10 = "PASS", "FAIL", "not-checked", "known-BD10"

EARLIEST_TIMESTAMP_S = 1406851200  # backend EARLIEST_POSSIBLE_DATA_TIMESTAMP
LATEST_DAYS = 90
ALLOWED_EXTENSIONS = {"csv", "json", "mp4", "wav", "txt", "jpg"}  # mobile_endpoints.py ALLOWED_EXTENSIONS

# Tolerances (mFS0 report section 8; values marked "mine" are not in the report).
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
         "reachability": "reachability", "wifiLog": "wifi"}
CSV_STREAMS = ["ios_log", "accel", "gyro", "magnetometer", "devicemotion", "gps", "powerState", "proximity",
               "reachability", "wifiLog", "surveyTimings", "surveyAnswers"]
POWER_EVENTS = {"Charging", "Full", "Unplugged", "PowerUnknown", "Locked", "Unlocked"}
PROXIMITY_EVENTS = {"NearUser", "NotNearUser"}
REACHABILITY_EVENTS = {"cellular", "wifi", "unreachable"}  # mA117: wifi / cellular / unreachable

# Wi-Fi stream (mBD11d / mBD11e). Kept here, not in reference_headers.py: the backend table differs (A10c, open with Eli).
WIFI_IOS_HEADER = "timestamp,hashed MAC,frequency,RSSI"
WIFI_BACKEND_TABLE = "hashed MAC, frequency, RSSI"  # REFERENCE_UPLOAD_HEADERS[WIFI][IOS_API]
WIFI_BACKEND_CHUNK = "timestamp,UTC time,hashed MAC,frequency,RSSI"
HEADERS = {**REFERENCE_HEADERS, "wifiLog": WIFI_IOS_HEADER}
WIFI_MIN_GAP_MS = 10_000  # wifi_log_frequency_seconds minimum
WIFI_GAP_TOL_MS = 1000  # mine: sample time vs row time jitter
STEP_WAIT_MS = 15_000  # the expected row appears within 15 s after the step time
MAC_RE = re.compile(r"(?<![0-9A-Fa-f:])[0-9A-Fa-f]{1,2}(?::[0-9A-Fa-f]{1,2}){5}(?![0-9A-Fa-f:])")
# Free-text msg with commas / newlines (bugs-R1a.md BD10). survey_download error rows (StudyManager.swift:639-644) carry
# the same unescaped Alamofire error text; seen on the .invalid host in the mFS2 sim run.
BD10_EVENTS = {"upload error": "", "survey_download": "download surveys - error"}

NAME_RE = re.compile(r"^(?P<patient>[^_]+)_(?P<type>ios_log|[A-Za-z0-9]+)(?:_(?P<sid>[^_]+))?_(?P<ms>\d+)\.(?P<ext>[A-Za-z0-9]+)$")


def columns(stream: str) -> int:
    return len(HEADERS[stream].split(","))


class Report:
    def __init__(self):
        self.rows = []
        self.findings = []  # lines for a bug report (A2): never swallowed
        self.notes = []

    def add(self, stream, check, status, detail=""):
        self.rows.append((stream, check, status, detail))

    def fail(self, stream, check, detail, finding=None):
        """FAIL row plus a FINDING line: what looks wrong on a device run."""
        self.add(stream, check, FAIL, detail)
        self.findings.append(f"FINDING [{stream}/{check}]: {finding or detail}")

    @property
    def failed(self):
        return any(r[2] == FAIL for r in self.rows)

    def markdown(self, title="fake-study verify"):
        counts = {s: sum(1 for r in self.rows if r[2] == s) for s in (PASS, FAIL, NOCHECK, BD10)}
        out = [f"# {title}", "", " / ".join(f"{k}: {v}" for k, v in counts.items()), "",
               "| Stream | Check | Result | Detail |", "| - | - | - | - |"]
        for stream, check, status, detail in self.rows:
            out.append(f"| {stream} | {check} | {status} | {detail.replace('|', '/').replace(chr(10), ' ')} |")
        for n in self.notes:
            out += ["", f"NOTE: {n}"]
        if self.findings:
            out.append("")
            out += self.findings
        return "\n".join(out) + "\n"


class DataFile:
    def __init__(self, path, patient, stype, sid, ms):
        self.path, self.patient, self.stype, self.sid, self.name_ms = path, patient, stype, sid, ms
        self.header = ""
        self.rows = []  # logical rows: str (ios_log rows may hold newlines)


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
        if stype not in HEADERS:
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
        if f.header != HEADERS[stream]:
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


def reach_rows(fs):
    out = []
    for f in fs:
        for row in f.rows:
            p = row.split(",")
            if len(p) > 1 and p[0].isdigit():
                out.append((int(p[0]), p[1]))
    return sorted(out)


def check_reachability_repeats(report, fs, ios_events=()):
    """BD11: a row only when the value changes; a relaunch (reachability_on between the rows) starts a fresh first row."""
    rows = reach_rows(fs)
    starts = [ts for ts, ev in ios_events if ev == "reachability_on"]
    bad = [f"{a[0]} {a[1]} then {b[0]} {b[1]}" for a, b in zip(rows, rows[1:])
           if a[1] == b[1] and not any(a[0] < s <= b[0] for s in starts)]
    if bad:
        report.fail("reachability", "no-repeat", f"{len(bad)} consecutive rows with the same value; first: {bad[0]}")
    else:
        report.add("reachability", "no-repeat", PASS, f"{len(rows)} rows, none repeats its predecessor")


def wifi_hash_rows(fs):
    out = []
    for f in fs:
        for row in f.rows:
            p = row.split(",")
            if p[0].isdigit():
                out.append((int(p[0]), p))
    return sorted(out, key=lambda x: x[0])


def hash_ok(h, want_len):
    if len(h) != want_len or not re.fullmatch(r"[A-Za-z0-9+/]+={0,2}", h):
        return False
    try:
        return len(base64.b64decode(h, validate=True)) == (64 if want_len == 88 else 32)
    except binascii.Error:
        return False


def check_wifi_file(report, fs, ds):
    rows = wifi_hash_rows(fs)
    plain = ds.get("use_anonymized_hashing") is False
    want = 44 if plain else 88
    bad_empty = [f"{ts}: {p[2:]!r}" for ts, p in rows if len(p) == 4 and (p[2] or p[3])]
    if bad_empty:
        report.fail("wifiLog", "empty-columns", f"{len(bad_empty)} rows with frequency or RSSI filled; first: {bad_empty[0]}")
    else:
        report.add("wifiLog", "empty-columns", PASS, "frequency and RSSI empty in every row")
    bad_hash = [f"{ts}: {p[1][:24]!r} len {len(p[1])}" for ts, p in rows if len(p) > 1 and not hash_ok(p[1], want)]
    kind = "SHA-256 (use_anonymized_hashing false)" if plain else "PBKDF2 (use_anonymized_hashing true)"
    if bad_hash:
        report.fail("wifiLog", "hash-format", f"{len(bad_hash)} rows not base64 of {want} chars; first: {bad_hash[0]}")
    else:
        report.add("wifiLog", "hash-format", PASS, f"base64, {want} characters, {kind}")
    gaps = [(b[0] - a[0], a[0]) for a, b in zip(rows, rows[1:]) if b[0] - a[0] < WIFI_MIN_GAP_MS - WIFI_GAP_TOL_MS]
    if gaps:
        report.fail("wifiLog", "min-gap", f"{len(gaps)} row pairs closer than 10 s; first: {gaps[0][0]} ms at {gaps[0][1]}")
    else:
        report.add("wifiLog", "min-gap", PASS, f"no two rows closer than 10 s (-{WIFI_GAP_TOL_MS} ms tolerance)")
    report.add("wifiLog", "header-vs-reference", NOCHECK,
               "A10c open with Eli: header checked against the iOS header only (see NOTE)")


def add_a10c_note(report):
    if not any("A10c" in n for n in report.notes):
        report.notes.append(
            f"A10c, open with Eli: backend REFERENCE_UPLOAD_HEADERS[WIFI][IOS_API] = `{WIFI_BACKEND_TABLE}`; backend chunk "
            f"header = `{WIFI_BACKEND_CHUNK}`; iOS writes `{WIFI_IOS_HEADER}`. Not called a failure either way.")


def check_no_raw_mac(report, files):
    bad = []
    for f in files:
        m = MAC_RE.search(f.path.read_text(errors="replace"))
        if m:
            bad.append(f"{f.path.name}: {m.group(0)}")
    if bad:
        report.fail("(all files)", "no-raw-mac", f"{len(bad)} files hold a MAC-like text; first: {bad[0]}")
    else:
        report.add("(all files)", "no-raw-mac", PASS, f"no xx:xx:xx:xx:xx:xx in {len(files)} files (all streams, ios_log)")


def unavailable_reason(msg):
    return re.split(r"[ (]", msg.strip(), maxsplit=1)[0]


def check_wifi_ios_log(report, ds, ios_msgs, wifi_ts, wifi_active):
    names = [ev for _, ev, _ in ios_msgs]
    if wifi_active:
        if "wifi_on" in names:
            report.add("ios_log", "wifi_on", PASS, "wifi_on present")
        else:
            report.fail("ios_log", "wifi_on", "wifi set and use_anonymized_hashing received, but no wifi_on event")
    else:
        why = "wifi flag off" if not ds.get("wifi") else "use_anonymized_hashing never received"
        if "wifi_on" in names:
            report.fail("ios_log", "wifi_on", f"wifi_on present but {why}")
        else:
            report.add("ios_log", "wifi_on", PASS, f"no wifi_on ({why})")
    # a good row (the app resets its last reason) or wifi_on / wifi_off between two events makes a repeat legal
    bad, last = [], None
    for kind, ts, val in sorted([("e", ts, (ev, msg)) for ts, ev, msg in ios_msgs] + [("w", t, None) for t in wifi_ts],
                                key=lambda x: (x[1], x[0] != "w")):
        if kind == "w":
            last = None
            continue
        ev, msg = val
        if ev == "wifi_info_unavailable":
            r = unavailable_reason(msg)
            if r == last:
                bad.append(f"{ts} {r}")
            last = r
        elif ev in ("wifi_on", "wifi_off"):
            last = None
    if bad:
        report.fail("ios_log", "wifi_info_unavailable-repeat",
                    f"{len(bad)} repeats of the same reason with no wifi row between; first: {bad[0]}")
    else:
        n = sum(1 for e in names if e == "wifi_info_unavailable")
        report.add("ios_log", "wifi_info_unavailable-repeat", PASS, f"{n} events, none repeats its reason in a row")


def parse_steps(text):
    """steps.tsv: host time ISO, step id, reachability value or -, wifi row yes/no, network label A/B/-. '#' lines and a header skipped."""
    steps = []
    for n, ln in enumerate(text.splitlines(), start=1):
        if not ln.strip() or ln.lstrip().startswith("#"):
            continue
        c = [x.strip() for x in ln.split("\t")]
        if len(c) != 5:
            raise ValueError(f"steps line {n}: want 5 tab-separated columns, got {len(c)}")
        try:
            dt = datetime.fromisoformat(c[0].replace("Z", "+00:00"))
        except ValueError:
            if not steps:  # header line
                continue
            raise ValueError(f"steps line {n}: {c[0]!r} is not an ISO time") from None
        if c[2] not in REACHABILITY_EVENTS | {"-"}:
            raise ValueError(f"steps line {n}: reachability {c[2]!r} not wifi / cellular / unreachable / -")
        if c[3] not in ("yes", "no", "any"):
            raise ValueError(f"steps line {n}: wifi row {c[3]!r} not yes / no / any")
        if c[4] not in ("A", "B", "-"):
            raise ValueError(f"steps line {n}: label {c[4]!r} not A / B / -")
        steps.append((int(dt.astimezone().timestamp() * 1000), c[1], c[2], c[3], c[4]))
    return sorted(steps)


def check_steps(report, steps, reach, wifi, end_ms, slack_ms):
    for i, (t0, sid, want_reach, want_wifi, _label) in enumerate(steps):
        nxt = steps[i + 1][0] if i + 1 < len(steps) else end_ms + slack_ms
        if want_reach != "-":
            got = [v for ts, v in reach if t0 - slack_ms <= ts <= t0 + STEP_WAIT_MS]
            if want_reach in got:
                report.add("steps", f"{sid} reachability", PASS, f"{want_reach} within 15 s")
            else:
                report.fail("steps", f"{sid} reachability", f"want {want_reach} within 15 s of {t0}; got {got or 'no row'}")
        hits = [ts for ts in wifi if t0 - slack_ms <= ts <= t0 + STEP_WAIT_MS]
        if want_wifi == "yes":
            if hits:
                report.add("steps", f"{sid} wifi row", PASS, f"row {hits[0] - t0} ms after the step")
            else:
                report.fail("steps", f"{sid} wifi row", f"no wifi row within 15 s of {t0}",
                            f"step {sid}: no wifi row within 15 s of the step. A join may lag (known unknown): report it, "
                            "not necessarily a bug.")
        elif want_wifi == "any":
            report.add("steps", f"{sid} wifi row", NOCHECK, "any: rows allowed, none required")
        else:
            late = [ts for ts in wifi if t0 + slack_ms < ts < nxt]
            if late:
                report.fail("steps", f"{sid} wifi row", f"{len(late)} wifi rows where none expected; first at {late[0]}")
            else:
                report.add("steps", f"{sid} wifi row", PASS, "no wifi row in the step window")


def check_labels(report, steps, wifi_rows_):
    by_label = {}
    for ts, p in wifi_rows_:
        idx = max((i for i, s in enumerate(steps) if s[0] <= ts), default=None)
        if idx is not None and steps[idx][4] != "-" and len(p) > 1:
            by_label.setdefault(steps[idx][4], set()).add(p[1])
    if not by_label:
        report.add("wifiLog", "same-network-same-hash", NOCHECK, "no wifi rows under a labelled step")
        report.add("wifiLog", "different-network-different-hash", NOCHECK, "no wifi rows under a labelled step")
        return
    many = {k: len(v) for k, v in by_label.items() if len(v) > 1}
    if many:
        report.fail("wifiLog", "same-network-same-hash", f"label(s) with more than one hash: {many}")
    else:
        report.add("wifiLog", "same-network-same-hash", PASS, f"labels {sorted(by_label)} each one hash")
    labels = sorted(by_label)
    if len(labels) < 2:
        report.add("wifiLog", "different-network-different-hash", NOCHECK, f"only label {labels[0]} has rows")
    else:
        shared = by_label[labels[0]] & by_label[labels[1]]
        if shared:
            report.fail("wifiLog", "different-network-different-hash", f"labels {labels[0]} and {labels[1]} share a hash")
        else:
            report.add("wifiLog", "different-network-different-hash", PASS, "labels A and B have different hashes")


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


def verify(directory, settings, window, now_s=None, slack_ms=WINDOW_SLACK_MS, steps=None):
    now_s = time.time() if now_s is None else now_s
    report = Report()
    ds = settings["device_settings"]
    patient_id = settings.get("patient_id")
    start, end = window
    window_s = (end - start) / 1000
    files = parse_files(Path(directory), report)
    by = {s: [f for f in files if f.stype == s] for s in CSV_STREAMS}
    ios_events, ios_msgs = [], []
    for f in by["ios_log"]:
        for row in f.rows:
            p = row.split(",", 5)
            if len(p) > 4 and p[0].isdigit():
                ios_events.append((int(p[0]), p[4]))
                ios_msgs.append((int(p[0]), p[4], p[5].split(",")[0] if len(p) > 5 else ""))
    ios_events.sort()
    ios_msgs.sort()
    # Wi-Fi stream runs only when the flag is on AND the server key was received (mA118)
    wifi_active = bool(ds.get("wifi")) and ds.get("use_anonymized_hashing") is not None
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
            if not (wifi_active if stream == "wifiLog" else ds.get(flag)):
                why = "flag off" if not ds.get(flag) else "use_anonymized_hashing never received"
                report.add(stream, "enabled", FAIL if fs else PASS, f"{why} but {len(fs)} files" if fs else f"{why}, no files")
                continue
        if not fs:
            if stream in ("powerState", "proximity"):
                report.add(stream, "enabled", NOCHECK, "on-change stream: no change in the run is legal")
            elif stream == "wifiLog":
                report.add(stream, "enabled", NOCHECK, "no rows: needs a joined Wi-Fi and Precise location (steps decide)")
                add_a10c_note(report)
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
        if stream == "wifiLog":
            check_wifi_file(report, fs, ds)
            add_a10c_note(report)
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
            check_reachability_repeats(report, fs, ios_events)
        elif stream == "gps":
            check_gps(report, fs, settings)
    check_no_raw_mac(report, files)
    if by["ios_log"]:
        check_wifi_ios_log(report, ds, ios_msgs, [t for t, _ in wifi_hash_rows(by["wifiLog"])], wifi_active)
    if steps:
        check_steps(report, steps, reach_rows(by["reachability"]), [t for t, _ in wifi_hash_rows(by["wifiLog"])], end, slack_ms)
        check_labels(report, steps, wifi_hash_rows(by["wifiLog"]))
    else:
        report.add("steps", "all", NOCHECK, "no --steps file: step expectations and network labels not checked")
    if by["ios_log"]:
        n = sum(1 for f in by["ios_log"] for r in f.rows if is_bd10(f, r))
        report.add("ios_log", "upload errors", BD10 if n else NOCHECK,
                   f"{n} 'upload error' rows (expected with the .invalid host; BD10 free text)" if n else "no upload error rows")
    return report


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dir", required=True)
    ap.add_argument("--settings", required=True)
    ap.add_argument("--window", required=True, nargs=2, type=int, metavar=("START_MS", "END_MS"))
    ap.add_argument("--report")
    ap.add_argument("--slack-ms", type=int, default=WINDOW_SLACK_MS)
    ap.add_argument("--steps", help="steps.tsv: host time ISO, step id, reachability value or -, wifi row yes/no/any, label A/B/-")
    a = ap.parse_args(argv)
    settings = json.loads(Path(a.settings).read_text())
    try:
        steps = parse_steps(Path(a.steps).read_text()) if a.steps else None
    except ValueError as e:
        print(f"verify: {e}", file=sys.stderr)
        return 2
    rep = verify(a.dir, settings, tuple(a.window), slack_ms=a.slack_ms, steps=steps)
    md = rep.markdown(f"fake-study verify: {settings.get('set', '?')}")
    if a.report:
        Path(a.report).write_text(md)
    print(md)
    return 1 if rep.failed else 0


if __name__ == "__main__":
    sys.exit(main())
