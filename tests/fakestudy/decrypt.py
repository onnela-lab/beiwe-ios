#!/usr/bin/env python3
"""Decrypts Beiwe device files; adapted from beiwe-backend libs/encryption.py DeviceDataDecryptor.

No Django/Sentry/models; stdlib + the openssl CLI. Keeps the backend's leniencies (last-byte-only PKCS strip,
trailing partial block dropped, empty lines dropped) but records each one in DecryptResult.notes, so a test can
tell "decrypted" from "decrypted because the backend would forgive it".

lib:  decrypt_bytes(data, private_key_path) -> DecryptResult;  decrypt_file(path, private_key_path)
cli:  python3 -I tests/fakestudy/decrypt.py --key KEY --in DIR --out DIR
"""
import argparse
import base64
import binascii
import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass, field

URLSAFE = set(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_=")


class KeyError_(ValueError):
    """The file's key line cannot be decrypted (wrong key, junk key line, empty file)."""


@dataclass
class DecryptResult:
    lines: list = field(default_factory=list)  # decrypted text lines, in order (embedded newlines kept inside one item)
    notes: list = field(default_factory=list)  # each leniency the backend would silently accept
    data: bytes = b""  # decrypted lines joined with b"\n" (the backend's output; audio: the raw bytes)
    bad_lines: list = field(default_factory=list)  # indices (into non-empty lines, key line = 0) not decryptable

    @property
    def ok(self) -> bool:
        return not self.bad_lines


def _b64(b: bytes) -> bytes:
    # the app's alphabet: std base64 with / -> _ and + -> -, `=` kept
    return base64.b64decode(b.replace(b"_", b"/").replace(b"-", b"+"), validate=True)


def _openssl(*args: str, data: bytes = b"") -> bytes:
    return subprocess.run(["openssl", *args], input=data, capture_output=True, check=True).stdout


def _load_private(path) -> tuple:
    text = _openssl("rsa", "-in", str(path), "-noout", "-text").decode()

    def field_int(name: str) -> int:
        m = re.search(name + r":\s*\n((?:\s+[0-9a-f:]+\n)+)", text)
        return int(m.group(1).replace(":", "").replace(" ", "").replace("\n", ""), 16)

    n, d = field_int("modulus"), field_int("privateExponent")
    return n, d, (n.bit_length() + 7) // 8


def _extract_aes_key(key_line: bytes, rsa: tuple) -> bytes:
    n, d, size = rsa
    for c in key_line:
        if c not in URLSAFE:
            raise KeyError_(f"key line has non-base64url byte {c:#x}")
    try:
        block = _b64(key_line)
    except (binascii.Error, ValueError) as e:
        raise KeyError_(f"key line not base64: {e}")
    # raw RSA, no padding, exactly the backend's rsa_decrypt
    plain = pow(int.from_bytes(block, "big"), d, n).to_bytes(size, "big").lstrip(b"\x00")
    try:
        key = _b64(plain)
    except (binascii.Error, ValueError):
        raise KeyError_("RSA result is not base64 (wrong key, or RSA blob with a leading zero byte)")
    if len(key) != 16:
        raise KeyError_(f"decryption key not 128 bits: {len(key)} bytes")
    return key


def _decrypt_line(line: bytes, aes_key: bytes, idx: int, notes: list) -> bytes:
    parts = line.split(b":")
    if len(parts) != 2:
        raise ValueError(f"expected iv:data, found {len(parts)} colon-separated parts")
    iv, raw = _b64(parts[0]), _b64(parts[1])
    if len(raw) < 16:
        raise ValueError(f"data under 16 bytes ({len(raw)})")
    if len(iv) < 16:
        raise ValueError(f"iv under 16 bytes ({len(iv)})")
    if len(iv) != 16:
        raise ValueError(f"iv not 16 bytes ({len(iv)})")
    over = len(raw) % 16
    if over:
        notes.append(f"line {idx}: data length {len(raw)} not a multiple of 16, trailing {over} bytes dropped")
        raw = raw[:-over]
    plain = _openssl("enc", "-d", "-aes-128-cbc", "-nopad", "-K", aes_key.hex(), "-iv", iv.hex(), data=raw)
    n = plain[-1]
    # backend strips by the last byte alone and never checks the rest
    if n == 0 or n > 16 or plain[-n:] != bytes([n]) * n:
        notes.append(f"line {idx}: PKCS7 padding invalid (last byte {n}); stripped by last byte only, as the backend does")
    return plain[:-n] if n else plain


def decrypt_bytes(data: bytes, private_key_path) -> DecryptResult:
    res = DecryptResult()
    raw_lines = data.split(b"\n")
    lines = [ln for ln in raw_lines if ln != b""]
    empties = len(raw_lines) - len(lines)
    # a single trailing newline is the normal end of a csv file; anything else was dropped silently
    inner = empties - (1 if raw_lines and raw_lines[-1] == b"" else 0)
    if inner > 0:
        res.notes.append(f"{inner} empty line(s) dropped")
    if not lines:
        raise KeyError_("file has no data")
    if data.count(b"\x00") == len(data):
        raise KeyError_("file is all null bytes")
    if b"\x00" in data:
        res.notes.append(f"{data.count(bytes(1))} null byte(s) in file")
    aes_key = _extract_aes_key(lines[0], _load_private(private_key_path))
    good = []
    for idx, line in enumerate(lines[1:], start=1):
        try:
            good.append(_decrypt_line(line, aes_key, idx, res.notes))
        except (ValueError, binascii.Error, subprocess.CalledProcessError) as e:
            res.bad_lines.append(idx)
            res.notes.append(f"line {idx}: undecryptable: {e}")
    res.data = b"\n".join(good)
    non_utf8 = 0
    for g in good:
        try:
            res.lines.append(g.decode("utf-8"))
        except UnicodeDecodeError:
            non_utf8 += 1
            res.lines.append(g.decode("utf-8", errors="replace"))
    if non_utf8:
        res.notes.append(f"{non_utf8} line(s) not valid utf-8, replaced in .lines (binary/audio: use .data)")
    return res


def decrypt_file(path, private_key_path) -> DecryptResult:
    with open(path, "rb") as f:
        return decrypt_bytes(f.read(), private_key_path)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--key", required=True)
    ap.add_argument("--in", dest="src", required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    total = failed = noted = 0
    for name in sorted(os.listdir(a.src)):
        p = os.path.join(a.src, name)
        if not os.path.isfile(p):
            continue
        total += 1
        try:
            r = decrypt_file(p, a.key)
        except KeyError_ as e:
            failed += 1
            print(f"FAIL {name}: {e}", file=sys.stderr)
            with open(os.path.join(a.out, name + ".notes.json"), "w") as f:
                json.dump([f"undecryptable file: {e}"], f, indent=1)
            continue
        with open(os.path.join(a.out, name), "wb") as f:
            f.write(r.data)
        if r.notes:
            noted += 1
            with open(os.path.join(a.out, name + ".notes.json"), "w") as f:
                json.dump(r.notes, f, indent=1)
        if not r.ok:
            failed += 1
    print(f"decrypted {total - failed}/{total} files, {noted} with notes, {failed} failed -> {a.out}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
