# tests/fakestudy

Fake-study tooling (see `llm/fake-study.md`). Stdlib + `openssl` only; run from the repo root.

- Tests: `python3 -I -m unittest discover -s tests/fakestudy -p 'test_decrypt.py'`
- Keys (once): `python3 -I tests/fakestudy/keygen.py`
  - writes `private.pem`, `public.pem`, `client_public_key.txt` to `<main checkout>/build/fakestudy/keys/` (env `FAKESTUDY_KEYS` overrides)
  - never overwrites; regenerate with `--force` (then commit the new `fixtures/fakestudy_public_key.txt`)
  - only `fixtures/fakestudy_public_key.txt` (public half) is committed; the private key stays untracked
- Decrypt a pulled folder: `python3 -I tests/fakestudy/decrypt.py --key build/fakestudy/keys/private.pem --in PULLED --out DECRYPTED`
  - same file names out; `<name>.notes.json` only when the backend would have silently forgiven something (or the file failed)
  - exit 1 if any file has an undecryptable line or key line
- Library: `from decrypt import decrypt_bytes, decrypt_file` -> `DecryptResult(lines, notes, data, bad_lines)`; wrong key raises `decrypt.KeyError_`

## verify and studyjson

- All tests (run from the repo root; prints the rc line): `python3 -I -m unittest discover -s tests/fakestudy -p 'test_*.py'; echo rc=$?`
- Study JSON + settings for one knob set: `python3 -I tests/fakestudy/studyjson.py --set baseline --patient-id fake0001 --out-dir OUT [--gps-seed LAT,LON]`
  - `--list` shows the knob sets (baseline = all 8 sensors on, on 60 s / off 30 s; each other set changes one knob)
  - writes `OUT/study.json` and `OUT/settings.json` (the verifier's input); prints the JSON and an `idevicedebug -e BEIWE_UITEST_STUDY_JSON=... run` line, runs nothing
  - host is `https://fakestudy.invalid`; key from `fixtures/fakestudy_public_key.txt`
- Verify a decrypted folder: `python3 -I tests/fakestudy/verify.py --dir DECRYPTED --settings OUT/settings.json --window START_MS END_MS [--report out.md] [--slack-ms 2000]`
  - markdown table: PASS / FAIL / not-checked (reason) / known-BD10; exit 0 only when nothing FAILs
  - `--steps steps.tsv` (device runs, BD11): tab-separated `host time ISO`, `step id`, `reachability value or -`, `wifi row yes|no|any` (any = rows allowed, none required), `network label A|B|-`; a `#` line or a header line is skipped; a naive time is read as host local time; exit 2 on a bad file
  - after the table: `NOTE:` lines (A10c wifiLog header, open with Eli) and `FINDING` lines (anything wrong on a device run, for a bug report)
  - knob sets `wifi` / `wifi_plain` (wifi on, 30 s, `use_anonymized_hashing` true / false) switch on the wifiLog checks; `wifi_no_key` = flag on, key never received (nothing expected); the Wi-Fi stream is expected only when the flag and the key are both set
  - START_MS/END_MS = host clock ms when the run began and ended
- `reference_headers.py` holds the backend iOS headers; `test_reference_headers.py` compares them with the Swift sources (text parse).

## simulator run

- Command (hold the `sim` lock; the script resets the app container; two simulators booted = pass `--sim`):
  - `python3 -I llm/sh/splock.py run --lock sim --label fakestudy -- python3 -I tests/fakestudy/run_sim.py --set baseline --minutes 15 --sim UDID --out OUT`
  - needs the Debug2 simulator build of this tree (`xb`; the script finds it in DerivedData via the workspace path, or `--app PATH`) and `<main checkout>/build/fakestudy/keys/private.pem`
  - `--set` any `studyjson.py --list` name; `--off gps,power_state` forces more flags off
- Steps: write `OUT/study.json` + `settings.json`, uninstall, install, grant location-always, launch with `SIMCTL_CHILD_BEIWE_UITEST_*`, start `simctl location start` (a 4 m/s line north) when GPS is on, wait, terminate, copy `currentdata/` + `uploaddata/` to `OUT/pulled/`, decrypt to `OUT/decrypted/`, verify with the window launch..stop (`OUT/window.txt`, ms)
- Outputs: `OUT/verify-report.md` (verifier table + rows per stream); exit code = verify's; one progress line per 30 s (the run guard kills 60 s of silence)
- The simulator cannot check (forced off in `run_sim.py` `SIM_LACKS`): accelerometer, gyro, magnetometer, devicemotion, proximity (no hardware, no files)
  - also not checked: rates of those four, power rows (the simulator battery never changes: no `powerState` file is legal), survey streams (no survey seeded), fuzz (no `gps_seed`), real GPS accuracy (simulated points report accuracy 5, altitude 0)
  - GPS file names carry the flush time (first write after 100 cached rows), not the first row time
- P3 on a phone adds: the five hardware streams and their rates, power and proximity events (cable, hand), real GPS under the Always grant, BGTask / background behaviour, real file pull (afcclient), real iOS version differences
- Free-text error rows: `upload error` and `survey_download` "download surveys - error" rows carry unescaped error text (BD10 class); the verifier reports them as known-BD10
