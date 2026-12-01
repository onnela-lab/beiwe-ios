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
  - START_MS/END_MS = host clock ms when the run began and ended
- `reference_headers.py` holds the backend iOS headers; `test_reference_headers.py` compares them with the Swift sources (text parse).
