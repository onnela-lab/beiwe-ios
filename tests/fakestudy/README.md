# tests/fakestudy

Fake-study tooling. Stdlib + `openssl` only; run from the repo root.

- Tests (all, no device needed): `python3 -I -m unittest discover -s tests/fakestudy -p 'test_*.py'; echo rc=$?`; one file: `-p 'test_decrypt.py'`
- Keys (once): `python3 -I tests/fakestudy/keygen.py`
  - writes `private.pem`, `public.pem`, `client_public_key.txt` to `<main checkout>/build/fakestudy/keys/` (env `FAKESTUDY_KEYS` overrides)
  - never overwrites; regenerate with `--force` (then commit the new `fixtures/fakestudy_public_key.txt`)
  - refuses (exit 2) a keys dir that is inside a git tree and not ignored, or holds tracked files
  - only `fixtures/fakestudy_public_key.txt` (public half) is committed; the private key stays untracked
- Decrypt a pulled folder: `python3 -I tests/fakestudy/decrypt.py --key build/fakestudy/keys/private.pem --in PULLED --out DECRYPTED`
  - same file names out; `<name>.notes.json` only when the backend would have silently forgiven something (or the file failed)
  - exit 1 if any file has an undecryptable line or key line; the runners pass that code to `verify.py --decrypt-rc` (FAIL row `decrypt`) and fail the run
- Library: `from decrypt import decrypt_bytes, decrypt_file` -> `DecryptResult(lines, notes, data, bad_lines)`; wrong key raises `decrypt.KeyError_`

## verify and studyjson

- All tests (run from the repo root; prints the rc line): `python3 -I -m unittest discover -s tests/fakestudy -p 'test_*.py'; echo rc=$?`
- Study JSON + settings for one knob set: `python3 -I tests/fakestudy/studyjson.py --set baseline --patient-id fake0001 --out-dir OUT [--gps-seed LAT,LON]`
  - `--list` shows the knob sets (baseline = all 8 sensors on, on 60 s / off 30 s; each other set changes one knob)
  - writes `OUT/study.json` and `OUT/settings.json` (the verifier's input); prints the JSON and an `idevicedebug -e BEIWE_UITEST_STUDY_JSON=... run` line, runs nothing
  - host is `https://fakestudy.invalid`; key from `fixtures/fakestudy_public_key.txt`
- Verify a decrypted folder: `python3 -I tests/fakestudy/verify.py --dir DECRYPTED --settings OUT/settings.json --window START_MS END_MS [--report out.md] [--slack-ms 2000]`
  - markdown table: PASS / FAIL / not-checked (reason) / known-BD10; exit 0 only when nothing FAILs
  - `--decrypt-rc N` (N from `decrypt.py`): non-zero adds a FAIL row `decrypt`
  - known-BD10 only for the known message starts (`upload ERROR: Optional(Error Domain=NSURLErrorDomain`, `download surveys - error`); other text in those rows FAILs; the count of merged continuation lines is printed
  - START_MS/END_MS = host clock ms when the run began and ended
- `reference_headers.py` holds the backend iOS headers; `test_reference_headers.py` compares them with the Swift sources (text parse).

## simulator run

- Command (no other run may use the simulator meanwhile; the script resets the app container; two simulators booted = pass `--sim`):
  - `python3 -I tests/fakestudy/run_sim.py --set baseline --minutes 15 --sim UDID --out OUT`
  - needs the Debug2 simulator build of this tree (the `Beiwe2` scheme, `xcodebuild` as in CLAUDE.md; the script finds it in DerivedData via the workspace path, or `--app PATH`) and `<main checkout>/build/fakestudy/keys/private.pem`
  - `--set` any `studyjson.py --list` name; `--off gps,power_state` forces more flags off
- Steps: write `OUT/study.json` + `settings.json`, uninstall, install, grant location-always, launch with `SIMCTL_CHILD_BEIWE_UITEST_*`, start `simctl location start` (a 4 m/s line north) when GPS is on, wait, terminate, copy `currentdata/` + `uploaddata/` to `OUT/pulled/`, decrypt to `OUT/decrypted/`, verify with the window launch..stop (`OUT/window.txt`, ms)
- Outputs: `OUT/verify-report.md` (verifier table + rows per stream); exit code = verify's; one progress line per 30 s (the run guard kills 60 s of silence)
- The simulator cannot check (forced off in `run_sim.py` `SIM_LACKS`): accelerometer, gyro, magnetometer, devicemotion, proximity (no hardware, no files)
  - also not checked: rates of those four, power rows (the simulator battery never changes: no `powerState` file is legal), survey streams (no survey seeded), fuzz (no `gps_seed`), real GPS accuracy (simulated points report accuracy 5, altitude 0)
  - GPS file names carry the flush time (first write after 100 cached rows), not the first row time
- P3 on a phone adds: the five hardware streams and their rates, power and proximity events (cable, hand), real GPS under the Always grant, BGTask / background behaviour, real file pull (afcclient), real iOS version differences
- Free-text error rows: `upload error` and `survey_download` "download surveys - error" rows carry unescaped error text (BD10 class); the verifier reports them as known-BD10

## seed file mode (no debugger)

- Why: the env-var seed (`BEIWE_UITEST_STUDY_JSON`) needs `idevicedebug` = a debugger attached = BGTasks never run. The seed file needs none.
- App (Debug2 only, `#if UITEST_SEEDING` in `AppDelegate.swift`; Release2 never compiles it): at launch reads `Documents/beiwe_fakestudy_seed.json` = `{"study": <Study JSON>, "password": "..."}`
  - same mapping and database save as the env path (one shared helper)
  - after a good seed the file is renamed to `beiwe_fakestudy_seed.consumed.json`, so a relaunch keeps the database and the collected data
  - bad JSON: file left in place, `NSLog` line `fakestudy seed: ... not seeding`, no crash (`fatalError` stays on the env path only)
  - env var wins when both are present; Sentry is skipped while a seed or consumed file exists
- Place it: `python3 -I tests/fakestudy/place_seed.py --target sim|phone [--udid U] --settings baseline [--out DIR] [--off gps,...]`
  - `sim`: app must be installed; writes into `simctl get_app_container <udid|booted> harvard.lab.onnela.beiwe.ios data`/Documents; the sim-lacking sensors are forced off as in `run_sim.py`
  - `phone`: prints the command; `--run` executes it (verified on a phone: 81 pass, 0 fail)
    - `printf 'put SEED Documents/beiwe_fakestudy_seed.json\nls Documents\nquit\n' | timeout 60 afcclient -u UDID --container harvard.lab.onnela.beiwe.ios`
    - `--container` is the app container root, so the target path starts with `Documents/`
    - afcclient quirks: exits 0 on errors and spins at stdin EOF; so commands go on stdin, `timeout` wraps it, and `--run` checks that the seed name shows in the listing
    - use a registered test device only, never a personal phone
  - all sensors stay on for `phone` (the phone has the hardware)
- Simulator run: `run_sim.py --seed-mode file ...` (default `env` = unchanged)
  - installs, places the file, launches with no study env, runs, pulls, decrypts, verifies as before
  - then checks the seed was consumed (seed file gone, `.consumed` present), relaunches 25 s with no seed and requires: database file birth time unchanged (a reseed recreates the database), data file count not lower, no `fakestudy seed: seeded from` line in the simulator unified log for that window (`OUT/launch2.log`; `simctl --stderr` stays empty for NSLog)
  - check by hand: `xcrun simctl spawn UDID log show --last 15m --predicate 'eventMessage contains "fakestudy seed"'`
  - prints `run_sim: seed file check ok|FAIL`; exit code is non-zero on a FAIL

## phone run (no debugger)

- Command (a registered test device; Debug2 app of this tree installed on it):
  - `FAKESTUDY_DEVICES_FILE=devices.json python3 -I tests/fakestudy/run_phone.py --set baseline --minutes 15 --out OUT [--device NAME]`
  - `--device` defaults to env `FAKESTUDY_DEVICE`; `devices.json` = `{"devices": {"NAME": {"udid": "..."}}}`, kept outside the repo; no default path
  - exit code: verify's, else decrypt's
- Steps: write `OUT/study.json` + `settings.json`, list old data (other patient ids stay untouched), place the seed with afcclient, launch with `idevicedebug --detach -e BEIWE_KEEP_SCREEN_ON=1` (detach = no debugger, BGTasks can run), after 75 s pull + decrypt + print the first reachability rows, wait, stop the app, check the seed is consumed, pull, decrypt, verify (window launch..stop)
- Outputs: `OUT/verify-report.md` (verifier table + per-stream rows), `OUT/early/`, `OUT/pulled/`, `OUT/decrypted/`
- Only files created since the launch (13-digit ms in the name >= launch time) are pulled and decrypted; older files of the same patient id stay on the phone and the runner prints how many were skipped
- A `wifi` reachability row does NOT prove Wi-Fi is on: the app writes `wifi` whenever the network path is not expensive, so a phone with no network at all writes it too. Read the log for `The Internet connection appears to be offline` rows (the runner prints their count): with those, the phone is offline
- afcclient timeouts come from Python (macOS has no `timeout` binary; the shell helper is invisible to subprocess)
