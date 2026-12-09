"""verify.py on a synthetic good run (must pass) and one broken copy per check (must name the FAIL)."""
import contextlib
import io
import json
import shutil
import tempfile
import unittest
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
            msg = 'upload ERROR: Optional(Error Domain=NSURLErrorDomain Code=-1003 "host"\nsecond line, more) for file f'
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

    def test_upload_error_with_unknown_text_still_fails(self):
        self.edit("ios_log", lambda ls: [ln.replace("upload ERROR: Optional(Error Domain=NSURLErrorDomain", "garbage") for ln in ls])
        self.assertFails(self.run_verify(), "ios_log", "columns")

    def test_merged_continuation_lines_are_counted(self):
        detail = find(self.run_verify(), "ios_log", "upload errors")[0][3]
        self.assertIn("1 continuation lines merged", detail)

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


if __name__ == "__main__":
    unittest.main()
