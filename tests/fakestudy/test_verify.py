"""verify.py on a synthetic good run (must pass) and one broken copy per check (must name the FAIL)."""
import base64
import contextlib
import io
import json
import re
import shutil
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

import verify
from reference_headers import REFERENCE_HEADERS

S = 1_800_000_000_000  # run start, ms
END = S + 400_000
PID = "fake0001"
NOW_S = S // 1000
ON, OFF = 60_000, 30_000
SENSOR_STREAMS = ["accel", "gyro", "magnetometer", "devicemotion"]
FLAG_OF = {"accel": "accelerometer", "gyro": "gyro", "magnetometer": "magnetometer", "devicemotion": "devicemotion",
           "gps": "gps"}
EVENT_PREFIX = {"accel": "accel", "gyro": "gyro", "magnetometer": "magnetometer", "devicemotion": "devicemotion",
                "gps": "gps"}  # ios_log event prefix per stream
SEED = {"lat": 42.3601, "lon": -71.0589}


def settings(**over):
    ds = {f: True for f in ["accelerometer", "gyro", "magnetometer", "devicemotion", "gps", "power_state", "proximity",
                            "reachability"]}
    for f in FLAG_OF.values():
        ds[f"{f}_on_duration_seconds"] = 60
        ds[f"{f}_off_duration_seconds"] = 30
    ds.update(accelerometer_frequency=10, gyro_frequency=10, create_new_data_files_frequency_seconds=300,
              use_gps_fuzzing=False)
    ds.update(over)
    return {"set": "test", "patient_id": PID, "participantConsented": True, "device_settings": ds, "gps_seed": SEED}


def on_windows():
    out, t = [], S + 1500
    while t < END:
        out.append((t, min(t + ON, END)))
        t += ON + OFF
    return out


def sensor_row(stream, t):
    n = {"accel": 5, "gyro": 4, "magnetometer": 4, "devicemotion": 17}[stream]
    if stream == "accel":
        return f"{t},unknown,0.1,0.2,0.3"
    return ",".join([str(t)] + ["0.5"] * (n - 1))


def write(d, stream, first_ms, lines, name_ms=None):
    name = f"{PID}_{stream}_{name_ms if name_ms is not None else first_ms}.csv"
    Path(d, name).write_text(REFERENCE_HEADERS[stream] + "\n" + "\n".join(lines) + "\n")
    return name


def ios_log_rows():
    ev = []
    for a, b in on_windows():
        for prefix in EVENT_PREFIX.values():
            ev.append((a, f"{prefix}_on"))
            if b < END:
                ev.append((b, f"{prefix}_off"))
    ev.append((S + 1000, "launch"))
    ev.append((S + 1200, "reachability_on"))
    ev.append((S + 61_000, "upload error"))
    for t in range(S + 1500, END, 10_000):
        ev.append((t, "set_timer"))
    rows, n = [], 0
    for t, e in sorted(ev):
        msg = "Collecting"
        if e == "upload error":
            msg = 'bad, "host"\nsecond line, more'
        rows.append(f"{t},{S},used megabytes: 5,0.5,{e},{msg},,,,{n}")
        n += 1
    return rows


def make_good(d):
    for stream in SENSOR_STREAMS:
        hz = 10
        rows = []
        for a, b in on_windows():
            rows += [sensor_row(stream, t) for t in range(a, b, 1000 // hz)]
        write(d, stream, S + 1500, rows, name_ms=S + 6500)
    gps = []
    for a, b in on_windows():
        gps += [f"{t},{SEED['lat'] + 0.0001 * (t % 7 == 0)},{SEED['lon']},10.0,5.0" for t in range(a, b, 1000)]
    gps = [g if i % 5 else f"{g.split(',')[0]},{SEED['lat']},{SEED['lon']},10.0,5.0" for i, g in enumerate(gps)]
    gps = [f"{g.split(',')[0]},{SEED['lat']},{SEED['lon']},10.0,5.0" for g in gps]
    write(d, "gps", S + 1500, gps)
    write(d, "powerState", S + 5000, [f"{S + 5000},Charging,0.8", f"{S + 9000},Unlocked,0.8"])
    write(d, "proximity", S + 7000, [f"{S + 7000},NearUser", f"{S + 8000},NotNearUser"])
    write(d, "reachability", S + 1600, [f"{S + 1600},wifi", f"{S + 100000},cellular"])
    write(d, "ios_log", S + 1000, ios_log_rows())


def find(report, stream, check):
    return [r for r in report.rows if r[0] == stream and r[1] == check]


class VerifyBase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.dir = self.tmp / "data"
        self.dir.mkdir()
        make_good(self.dir)

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_verify(self, **over):
        return verify.verify(self.dir, settings(**over), (S, END), now_s=NOW_S)

    def edit(self, stream, fn):
        (p,) = self.dir.glob(f"{PID}_{stream}_*.csv")
        lines = p.read_text().split("\n")
        p.write_text("\n".join(fn(lines)))

    def assertFails(self, report, stream, check):
        rows = find(report, stream, check)
        self.assertTrue(rows, f"no row {stream}/{check}")
        self.assertTrue(any(r[2] == verify.FAIL for r in rows), f"{stream}/{check}: {rows}")


class GoodRun(VerifyBase):
    def test_good_folder_has_no_fail(self):
        rep = self.run_verify()
        self.assertFalse(rep.failed, rep.markdown())
        self.assertEqual(find(rep, "ios_log", "columns")[0][2], verify.BD10)
        for stream in SENSOR_STREAMS:
            self.assertEqual(find(rep, stream, "rate")[0][2], verify.PASS, find(rep, stream, "rate"))
            self.assertEqual(find(rep, stream, "duty")[0][2], verify.PASS, find(rep, stream, "duty"))
        self.assertEqual(find(rep, "gps", "fuzz")[0][2], verify.PASS)
        self.assertEqual(find(rep, "surveyTimings", "enabled")[0][2], verify.NOCHECK)

    def test_cli_exit_codes_and_report(self):
        (self.tmp / "s.json").write_text(json.dumps(settings()))
        out = self.tmp / "r.md"
        args = ["--dir", str(self.dir), "--settings", str(self.tmp / "s.json"), "--window", str(S), str(END),
                "--report", str(out)]
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(verify.main(args), 0)
            self.assertIn("| Stream | Check | Result | Detail |", out.read_text())
            self.edit("proximity", lambda ls: [ls[0], f"{S + 7000},Near"] + ls[2:])
            self.assertEqual(verify.main(args), 1)


class BrokenRuns(VerifyBase):
    def test_wrong_header(self):
        self.edit("accel", lambda ls: ["timestamp,x,y,z"] + ls[1:])
        self.assertFails(self.run_verify(), "accel", "header")

    def test_seconds_not_ms(self):
        self.edit("gyro", lambda ls: [ls[0]] + [r[:10] + r[13:] if r else r for r in ls[1:]])
        rep = self.run_verify()
        self.assertFails(rep, "gyro", "ts-format")  # the backend would accept 10 digits: only this check sees it

    def test_out_of_window(self):
        self.edit("magnetometer", lambda ls: ls[:-2] + [f"{END + 60_000},1,2,3", ""])
        self.assertFails(self.run_verify(), "magnetometer", "ts-window")

    def test_non_monotonic(self):
        self.edit("accel", lambda ls: [ls[0], ls[2], ls[1]] + ls[3:])
        self.assertFails(self.run_verify(), "accel", "monotonic")

    def test_wrong_rate(self):
        self.edit("accel", lambda ls: [ls[0]] + [r for i, r in enumerate(ls[1:]) if i % 2 == 0])
        self.assertFails(self.run_verify(), "accel", "rate")

    def test_rate_follows_configured_hz(self):
        self.assertFails(self.run_verify(accelerometer_frequency=20), "accel", "rate")

    def test_missing_duty_gap(self):
        (p,) = self.dir.glob(f"{PID}_ios_log_*.csv")
        keep = [ln for ln in p.read_text().split("\n") if ",gyro_off," not in ln and ",gyro_on," not in ln]
        keep.insert(1, f"{S + 1500},{S},m,0.5,gyro_on,x,,,,99")
        p.write_text("\n".join(keep))
        self.assertFails(self.run_verify(), "gyro", "duty")

    def test_duty_gap_wrong_length(self):
        self.assertFails(self.run_verify(gyro_on_duration_seconds=30), "gyro", "duty")

    def test_always_on_with_off_events(self):
        self.assertFails(self.run_verify(gyro_off_duration_seconds=0), "gyro", "duty")

    def test_odd_column_count(self):
        self.edit("devicemotion", lambda ls: ls[:3] + [ls[3] + ",9"] + ls[4:])
        self.assertFails(self.run_verify(), "devicemotion", "columns")

    def test_backend_would_drop_early_timecode(self):
        self.edit("gps", lambda ls: [ls[0], f"1000000000000,1,2,3,4"] + ls[2:])
        self.assertFails(self.run_verify(), "gps", "backend-rows")

    def test_non_digit_timestamp(self):
        self.edit("proximity", lambda ls: [ls[0], "12ab,NearUser"] + ls[2:])
        self.assertFails(self.run_verify(), "proximity", "ts-format")

    def test_flag_off_but_files(self):
        self.assertFails(self.run_verify(proximity=False), "proximity", "enabled")

    def test_flag_on_no_files(self):
        for p in self.dir.glob(f"{PID}_gyro_*.csv"):
            p.unlink()
        self.assertFails(self.run_verify(), "gyro", "enabled")

    def test_rotation_count(self):
        self.assertFails(self.run_verify(create_new_data_files_frequency_seconds=60), "ios_log", "rotation")

    def test_unknown_event_value(self):
        self.edit("reachability", lambda ls: [ls[0], f"{S + 1600},none"] + ls[2:])
        self.assertFails(self.run_verify(), "reachability", "values")

    def test_missing_reachability_first_row(self):
        self.edit("reachability", lambda ls: [ls[0], f"{S + 99000},wifi", ""])
        self.assertFails(self.run_verify(), "reachability", "first_run")

    def test_gps_out_of_range(self):
        self.edit("gps", lambda ls: [ls[0], f"{S + 1500},95.0,10.0,1,1"] + ls[2:])
        self.assertFails(self.run_verify(), "gps", "ranges")

    def test_fuzz_on_but_seed_point(self):
        self.assertFails(self.run_verify(use_gps_fuzzing=True), "gps", "fuzz")

    def test_filename_time_far_from_first_row(self):
        (p,) = self.dir.glob(f"{PID}_ios_log_*.csv")
        p.rename(self.dir / f"{PID}_ios_log_{S + 90_000}.csv")
        self.assertFails(self.run_verify(), "ios_log", "filename-time")

    def test_filename_rules(self):
        (self.dir / "fake0001_accel_12345.csv").write_text("x\n")
        (self.dir / "junk.txt").write_text("x\n")
        rep = self.run_verify()
        self.assertTrue(any(r[0] == "(files)" and r[2] == verify.FAIL for r in rep.rows))
        self.assertFails(rep, "accel", "filename-rules")

    def test_patient_id_mismatch(self):
        rep = verify.verify(self.dir, {**settings(), "patient_id": "other"}, (S, END), now_s=NOW_S)
        self.assertFails(rep, "ios_log", "filename-rules")

    def test_bad_power_level(self):
        self.edit("powerState", lambda ls: [ls[0], f"{S + 5000},Charging,high"] + ls[2:])
        self.assertFails(self.run_verify(), "powerState", "level")


class Bd10(VerifyBase):
    def test_upload_error_free_text_is_known_not_a_fail(self):
        rep = self.run_verify()
        self.assertEqual(find(rep, "ios_log", "upload errors")[0][2], verify.BD10)
        self.assertFalse(rep.failed, rep.markdown())

    def test_survey_download_error_free_text_is_known(self):
        self.edit("ios_log", lambda ls: [ln.replace(",set_timer,Collecting,", ",survey_download,download surveys - error: a, b,", 1)
                                         for ln in ls])
        rep = self.run_verify()
        self.assertEqual(find(rep, "ios_log", "columns")[0][2], verify.BD10)
        self.assertFalse(rep.failed, rep.markdown())

    def test_survey_download_other_msg_with_comma_still_fails(self):
        self.edit("ios_log", lambda ls: [ln.replace(",set_timer,Collecting,", ",survey_download,ok, b,", 1) for ln in ls])
        self.assertFails(self.run_verify(), "ios_log", "columns")

    def test_other_event_with_extra_comma_still_fails(self):
        self.edit("ios_log", lambda ls: [ln.replace(",set_timer,", ",set_timer,a,b,", 1) for ln in ls])
        self.assertFails(self.run_verify(), "ios_log", "columns")


HA = base64.b64encode(b"a" * 64).decode()  # PBKDF2 output shape: 64 bytes -> 88 characters
HB = base64.b64encode(b"b" * 64).decode()
SHA = base64.b64encode(b"c" * 32).decode()  # 44 characters
WIFI_HEADER = "timestamp,hashed MAC,frequency,RSSI"
WIFI_ROWS = [f"{S + 2000},{HA},,", f"{S + 40000},{HA},,", f"{S + 100500},{HB},,"]


def iso(ms):
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat()


GOOD_STEPS = "\n".join("\t".join(c) for c in [
    ("# host time", "step", "reach", "wifi", "label"),
    (iso(S + 1500), "S1", "wifi", "yes", "A"),
    (iso(S + 99000), "S2", "cellular", "yes", "B"),
    (iso(S + 200000), "S3", "-", "no", "-"),
]) + "\n"


class WifiBase(VerifyBase):
    def setUp(self):
        super().setUp()
        self.wifi_path = self.dir / f"{PID}_wifiLog_{S + 2000}.csv"
        self.write_wifi(WIFI_ROWS)
        self.add_ios([(S + 1300, "wifi_on", "wifi_collecting")])

    def write_wifi(self, rows, header=WIFI_HEADER):
        self.wifi_path.write_text(header + "\n" + "\n".join(rows) + "\n")

    def add_ios(self, events):
        (p,) = self.dir.glob(f"{PID}_ios_log_*.csv")
        lines = p.read_text().split("\n")
        for ts, ev, msg in events:
            i = next(k for k, ln in enumerate(lines) if k and re.match(r"\d{13},", ln) and int(ln[:13]) > ts)
            lines.insert(i, f"{ts},{S},m,0.5,{ev},{msg},,,,0")
        p.write_text("\n".join(lines))

    def run_wifi(self, **over):
        return self.run_verify(wifi=True, use_anonymized_hashing=True, **over)

    def steps_run(self, text=GOOD_STEPS, **over):
        return verify.verify(self.dir, settings(wifi=True, use_anonymized_hashing=True, **over), (S, END), now_s=NOW_S,
                             steps=verify.parse_steps(text))


class WifiFile(WifiBase):
    def test_good_wifi_run(self):
        rep = self.run_wifi()
        self.assertFalse(rep.failed, rep.markdown())
        for check in ("empty-columns", "hash-format", "min-gap", "header", "columns"):
            self.assertEqual(find(rep, "wifiLog", check)[0][2], verify.PASS, find(rep, "wifiLog", check))
        self.assertEqual(find(rep, "ios_log", "wifi_on")[0][2], verify.PASS)
        self.assertEqual(find(rep, "(all files)", "no-raw-mac")[0][2], verify.PASS)
        self.assertEqual(rep.findings, [])

    def test_a10c_note_quotes_both_headers_and_is_no_fail(self):
        rep = self.run_wifi()
        (note,) = [n for n in rep.notes if "A10c" in n]
        self.assertIn("hashed MAC, frequency, RSSI", note)
        self.assertIn("timestamp,hashed MAC,frequency,RSSI", note)
        self.assertIn("open with Eli", note)
        self.assertIn("NOTE: A10c", rep.markdown())
        self.assertEqual(find(rep, "wifiLog", "header-vs-reference")[0][2], verify.NOCHECK)

    def test_backend_table_string_header_is_not_accepted_silently(self):
        self.write_wifi(WIFI_ROWS, header="hashed MAC, frequency, RSSI")
        self.assertFails(self.run_wifi(), "wifiLog", "header")

    def test_utc_time_header_is_not_the_ios_header(self):
        self.write_wifi(WIFI_ROWS, header="timestamp,UTC time,hashed MAC,frequency,RSSI")
        self.assertFails(self.run_wifi(), "wifiLog", "header")

    def test_three_column_row(self):
        self.write_wifi(WIFI_ROWS[:1] + [f"{S + 40000},{HA}"] + WIFI_ROWS[2:])
        self.assertFails(self.run_wifi(), "wifiLog", "columns")

    def test_frequency_or_rssi_filled(self):
        self.write_wifi(WIFI_ROWS[:1] + [f"{S + 40000},{HA},2412,"] + WIFI_ROWS[2:])
        rep = self.run_wifi()
        self.assertFails(rep, "wifiLog", "empty-columns")
        self.assertTrue(any("empty-columns" in f for f in rep.findings))
        self.write_wifi(WIFI_ROWS[:1] + [f"{S + 40000},{HA},,-60"] + WIFI_ROWS[2:])
        self.assertFails(self.run_wifi(), "wifiLog", "empty-columns")

    def test_hash_length_follows_the_setting(self):
        self.write_wifi([f"{S + 2000},{SHA},,"])
        self.assertFails(self.run_wifi(), "wifiLog", "hash-format")  # 44 characters under PBKDF2
        rep = self.run_verify(wifi=True, use_anonymized_hashing=False)
        self.assertEqual(find(rep, "wifiLog", "hash-format")[0][2], verify.PASS)
        self.write_wifi(WIFI_ROWS)
        self.assertFails(self.run_verify(wifi=True, use_anonymized_hashing=False), "wifiLog", "hash-format")  # 88 under SHA-256

    def test_hash_not_base64(self):
        self.write_wifi([f"{S + 2000},{'!' * 88},,"])
        self.assertFails(self.run_wifi(), "wifiLog", "hash-format")
        self.write_wifi([f"{S + 2000},{'A' * 88},,"])  # right length and alphabet, but not 64 bytes (bad padding)
        self.assertFails(self.run_wifi(), "wifiLog", "hash-format")

    def test_raw_mac_in_wifi_file(self):
        self.write_wifi([f"{S + 2000},aa:bb:cc:dd:ee:ff,,"])
        rep = self.run_wifi()
        self.assertFails(rep, "(all files)", "no-raw-mac")
        self.assertTrue(any("no-raw-mac" in f for f in rep.findings))

    def test_raw_mac_in_ios_log_and_other_stream(self):
        self.add_ios([(S + 1400, "wifi_info_unavailable", "bad_bssid 0:1a:2B:3c:4d:5e")])
        self.assertFails(self.run_wifi(), "(all files)", "no-raw-mac")
        self.assertFalse(verify.MAC_RE.search("time 12:30:45 and 1:2:3:4:5"))

    def test_rows_closer_than_10_s(self):
        self.write_wifi([f"{S + 2000},{HA},,", f"{S + 7000},{HA},,"])
        self.assertFails(self.run_wifi(), "wifiLog", "min-gap")
        self.write_wifi([f"{S + 2000},{HA},,", f"{S + 12000},{HA},,"])  # exactly 10 s
        self.assertEqual(find(self.run_wifi(), "wifiLog", "min-gap")[0][2], verify.PASS)

    def test_files_without_the_key_or_flag(self):
        self.assertFails(self.run_verify(wifi=True), "wifiLog", "enabled")  # key never received: stream must stay off
        self.assertFails(self.run_verify(use_anonymized_hashing=True), "wifiLog", "enabled")  # wifi flag off

    def test_wifi_on_missing_or_unexpected(self):
        self.edit("ios_log", lambda ls: [ln for ln in ls if ",wifi_on," not in ln])
        self.assertFails(self.run_wifi(), "ios_log", "wifi_on")
        self.add_ios([(S + 1300, "wifi_on", "x")])
        self.assertFails(self.run_verify(), "ios_log", "wifi_on")  # flag off, event present

    def test_no_wifi_run_has_no_wifi_checks(self):
        self.wifi_path.unlink()
        self.edit("ios_log", lambda ls: [ln for ln in ls if ",wifi_on," not in ln])
        rep = self.run_verify()
        self.assertFalse(rep.failed, rep.markdown())
        self.assertEqual(find(rep, "wifiLog", "enabled")[0][2], verify.PASS)

    def test_enabled_but_no_rows_is_not_a_fail_alone(self):
        self.wifi_path.unlink()
        rep = self.run_wifi()
        self.assertEqual(find(rep, "wifiLog", "enabled")[0][2], verify.NOCHECK)
        self.assertFalse(rep.failed, rep.markdown())


class WifiIosLog(WifiBase):
    def test_same_reason_twice_in_a_row(self):
        self.add_ios([(S + 3000, "wifi_info_unavailable", "no_precise_location"),
                      (S + 13000, "wifi_info_unavailable", "no_precise_location")])
        rep = self.run_wifi()
        self.assertFails(rep, "ios_log", "wifi_info_unavailable-repeat")
        self.assertTrue(any("wifi_info_unavailable" in f for f in rep.findings))

    def test_reason_text_after_the_first_word_is_ignored(self):
        self.add_ios([(S + 3000, "wifi_info_unavailable", "not_wifi_or_no_entitlement (nil)"),
                      (S + 13000, "wifi_info_unavailable", "not_wifi_or_no_entitlement (other)")])
        self.assertFails(self.run_wifi(), "ios_log", "wifi_info_unavailable-repeat")

    def test_changed_reason_or_a_good_row_between_is_fine(self):
        self.add_ios([(S + 3000, "wifi_info_unavailable", "no_precise_location"),
                      (S + 13000, "wifi_info_unavailable", "bad_bssid")])
        self.assertEqual(find(self.run_wifi(), "ios_log", "wifi_info_unavailable-repeat")[0][2], verify.PASS)
        self.add_ios([(S + 50000, "wifi_info_unavailable", "bad_bssid")])  # the row at S+40000 sits between: legal repeat
        self.assertEqual(find(self.run_wifi(), "ios_log", "wifi_info_unavailable-repeat")[0][2], verify.PASS)


class ReachabilityValues(VerifyBase):
    def test_unreachable_allowed(self):
        self.edit("reachability", lambda ls: ls[:2] + [f"{S + 50000},unreachable", f"{S + 100000},cellular", ""])
        rep = self.run_verify()
        self.assertEqual(find(rep, "reachability", "values")[0][2], verify.PASS)
        self.assertFalse(rep.failed, rep.markdown())

    def test_consecutive_same_value(self):
        self.edit("reachability", lambda ls: ls[:2] + [f"{S + 50000},wifi", f"{S + 100000},cellular", ""])
        rep = self.run_verify()
        self.assertFails(rep, "reachability", "no-repeat")
        self.assertTrue(any("no-repeat" in f for f in rep.findings))

    def test_same_value_after_a_relaunch_is_legal(self):
        self.edit("reachability", lambda ls: ls[:2] + [f"{S + 50000},wifi", ""])
        self.assertFails(self.run_verify(), "reachability", "no-repeat")
        self.edit("ios_log", lambda ls: ls[:-1] + [f"{S + 49000},{S + 49000},m,0.5,reachability_on,x,,,,0", ""])
        # the row sits in file order, not time order: only the rule under test matters here
        rep = self.run_verify()
        self.assertEqual(find(rep, "reachability", "no-repeat")[0][2], verify.PASS, find(rep, "reachability", "no-repeat"))

    def test_other_is_still_unknown(self):
        self.edit("reachability", lambda ls: [ls[0], f"{S + 1600},other"] + ls[2:])
        self.assertFails(self.run_verify(), "reachability", "values")


class Steps(WifiBase):
    def test_good_steps(self):
        rep = self.steps_run()
        self.assertFalse(rep.failed, rep.markdown())
        self.assertEqual(len([r for r in rep.rows if r[0] == "steps" and r[2] == verify.PASS]), 5)
        self.assertEqual(find(rep, "wifiLog", "same-network-same-hash")[0][2], verify.PASS)
        self.assertEqual(find(rep, "wifiLog", "different-network-different-hash")[0][2], verify.PASS)

    def test_reachability_value_missing(self):
        steps = GOOD_STEPS.replace("\tcellular\t", "\tunreachable\t")
        rep = self.steps_run(steps)
        self.assertFails(rep, "steps", "S2 reachability")
        self.assertTrue(any("S2 reachability" in f for f in rep.findings))

    def test_reachability_too_late(self):
        steps = GOOD_STEPS.replace(iso(S + 99000), iso(S + 80000))  # row at +100000 is 20 s after
        self.assertFails(self.steps_run(steps), "steps", "S2 reachability")

    def test_wifi_row_missing_is_a_finding_about_the_join(self):
        self.write_wifi(WIFI_ROWS[:2])
        rep = self.steps_run()
        self.assertFails(rep, "steps", "S2 wifi row")
        self.assertTrue(any("known unknown" in f for f in rep.findings))

    def test_wifi_row_where_none_expected(self):
        self.write_wifi(WIFI_ROWS + [f"{S + 250000},{HB},,"])
        rep = self.steps_run()
        self.assertFails(rep, "steps", "S3 wifi row")

    def test_row_just_after_step_time_is_clock_slack(self):
        self.write_wifi(WIFI_ROWS + [f"{S + 201000},{HB},,"])  # 1 s after S3: inside the 2 s slack
        self.assertFalse(self.steps_run().failed)

    def test_same_label_two_hashes(self):
        self.write_wifi([WIFI_ROWS[0], f"{S + 40000},{HB},,", WIFI_ROWS[2]])
        self.assertFails(self.steps_run(), "wifiLog", "same-network-same-hash")

    def test_different_labels_same_hash(self):
        self.write_wifi(WIFI_ROWS[:2] + [f"{S + 100500},{HA},,"])
        self.assertFails(self.steps_run(), "wifiLog", "different-network-different-hash")

    def test_any_allows_rows_without_requiring_them(self):
        steps = GOOD_STEPS.replace("S3\t-\tno", "S3\t-\tany")
        self.write_wifi(WIFI_ROWS + [f"{S + 250000},{HB},,"])
        rep = self.steps_run(steps)
        self.assertEqual(find(rep, "steps", "S3 wifi row")[0][2], verify.NOCHECK)
        self.assertFalse(rep.failed, rep.markdown())

    def test_one_label_only_is_not_checked(self):
        steps = GOOD_STEPS.replace("\tB\n", "\t-\n")
        self.assertEqual(find(self.steps_run(steps), "wifiLog", "different-network-different-hash")[0][2], verify.NOCHECK)

    def test_no_steps_file_notes_it(self):
        rep = self.run_wifi()
        self.assertEqual(find(rep, "steps", "all")[0][2], verify.NOCHECK)

    def test_parse_steps(self):
        text = "host\tstep\treach\twifi\tlabel\n" + GOOD_STEPS + "\n"
        steps = verify.parse_steps(text)
        self.assertEqual([s[1] for s in steps], ["S1", "S2", "S3"])
        self.assertEqual(steps[0][0], S + 1500)
        for bad in ("x\tS1\twifi\tyes\tA\n", f"{iso(S)}\tS1\twifi\tyes\n", f"{iso(S)}\tS1\twifi\tmaybe\tA\n",
                    f"{iso(S)}\tS1\tnone\tyes\tA\n", f"{iso(S)}\tS1\twifi\tyes\tC\n"):
            if bad.startswith("x"):  # first line with a bad time counts as a header: needs a good line before to be an error
                bad = f"{iso(S)}\tS0\t-\tno\t-\n" + bad
            with self.assertRaises(ValueError, msg=bad):
                verify.parse_steps(bad)

    def test_cli_steps(self):
        (self.tmp / "s.json").write_text(json.dumps(settings(wifi=True, use_anonymized_hashing=True)))
        (self.tmp / "steps.tsv").write_text(GOOD_STEPS)
        args = ["--dir", str(self.dir), "--settings", str(self.tmp / "s.json"), "--window", str(S), str(END),
                "--steps", str(self.tmp / "steps.tsv")]
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(verify.main(args), 0)
            (self.tmp / "steps.tsv").write_text(GOOD_STEPS.replace("\tcellular\t", "\tunreachable\t"))
            self.assertEqual(verify.main(args), 1)
            (self.tmp / "steps.tsv").write_text("garbage\n")
            self.assertEqual(verify.main(args), 2)


if __name__ == "__main__":
    unittest.main()
