"""Run: python3 -I -m unittest discover -s tests/fakestudy -p 'test_decrypt.py' (from the repo root)."""
import base64
import json
import os
import subprocess
import sys
import tempfile
import textwrap
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import decrypt  # noqa: E402

VECTORS = os.path.join(HERE, "..", "Tests", "SurveyLogicTests", "Fixtures", "encryption_vectors.json")


def b64url(b: bytes) -> str:
    return base64.b64encode(b).decode().replace("/", "_").replace("+", "-")


def openssl(*args, data=b""):
    return subprocess.run(["openssl", *args], input=data, capture_output=True, check=True).stdout


def aes(key, iv, plain):
    return openssl("enc", "-aes-128-cbc", "-K", key.hex(), "-iv", iv.hex(), data=plain)


def make_pair(d):
    priv = os.path.join(d, "k.pem")
    openssl("genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", priv)
    return priv, decrypt._load_private(priv)


def key_line(aes_key, rsa):
    n, _d, size = rsa
    # leading-zero blobs fail on the backend too; callers pick keys that avoid it
    m = int.from_bytes(b64url(aes_key).encode(), "big")
    return b64url(pow(m, 65537, n).to_bytes(size, "big"))


def data_line(aes_key, iv, text: bytes):
    return b64url(iv) + ":" + b64url(aes(aes_key, iv, text))


KEY = bytes(range(16))
IV = bytes(range(0xA0, 0xB0))


class DecryptTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.priv, cls.rsa = make_pair(cls.tmp.name)
        cls.kl = key_line(KEY, cls.rsa)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def file(self, *lines, trailing="\n"):
        return ("\n".join([self.kl, *lines]) + trailing).encode()

    def test_round_trip_csv(self):
        rows = ["timestamp,x", "1,2", "", "über,日本語", "a\nb"]
        r = decrypt.decrypt_bytes(self.file(*[data_line(KEY, IV, t.encode()) for t in rows]), self.priv)
        self.assertEqual(r.lines, rows)
        self.assertEqual(r.notes, [])
        self.assertTrue(r.ok)

    def test_round_trip_audio_no_trailing_newline(self):
        audio = bytes((i * 7) % 256 for i in range(5000))
        r = decrypt.decrypt_bytes(self.file(data_line(KEY, IV, audio), trailing=""), self.priv)
        self.assertEqual(r.data, audio)

    def test_existing_vectors(self):
        with open(VECTORS) as f:
            v = json.load(f)
        pem = "-----BEGIN RSA PRIVATE KEY-----\n" + textwrap.fill(v["rsa"]["private_key_pkcs1_der_base64"], 64) + \
              "\n-----END RSA PRIVATE KEY-----\n"
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "v.pem")
            with open(p, "w") as f:
                f.write(pem)
            for kv in v["key_lines"]:
                aes_key = bytes.fromhex(kv["aes_key_hex"])
                dl = [x for x in v["data_lines"] if x["aes_key_hex"] == kv["aes_key_hex"]]
                if not dl:
                    continue
                raw = kv["expected"] + "".join(x["expected"] for x in dl)
                r = decrypt.decrypt_bytes(raw.encode(), p)
                # the "empty line" vector encrypts "" -> a padding-only block, decrypts to ""
                self.assertEqual(r.lines, [x["plaintext"] for x in dl])
                self.assertEqual(r.notes, [])
            for a in v["audio"]:
                raw = [x for x in v["key_lines"] if x["aes_key_hex"] == a["aes_key_hex"]][0]["expected"]
                raw += a["expected_iv_header"] + a["expected_body"]
                r = decrypt.decrypt_bytes(raw.encode(), p)
                self.assertEqual(r.data, bytes.fromhex(a["plaintext_hex"]), a["name"])

    def test_bad_padding_noted_and_stripped_by_last_byte(self):
        # 16 bytes of 'A' with no padding block: last byte 0x41 = 65 > 16
        ct = aes(KEY, IV, b"A" * 16)[:16]  # first block only
        line = b64url(IV) + ":" + b64url(ct)
        r = decrypt.decrypt_bytes(self.file(line), self.priv)
        self.assertTrue(any("padding invalid (last byte 65)" in n for n in r.notes), r.notes)
        self.assertTrue(r.ok)  # accepted, like the backend; the note is the only trace

    def test_trailing_partial_block_noted(self):
        good = aes(KEY, IV, b"hello")
        line = b64url(IV) + ":" + b64url(good + b"xyz")
        r = decrypt.decrypt_bytes(self.file(line), self.priv)
        self.assertEqual(r.lines, ["hello"])
        self.assertTrue(any("trailing 3 bytes dropped" in n for n in r.notes), r.notes)

    def test_short_iv_and_short_data_are_undecryptable(self):
        ok = data_line(KEY, IV, b"fine")
        short_iv = b64url(IV[:8]) + ":" + b64url(aes(KEY, IV, b"x"))
        short_data = b64url(IV) + ":" + b64url(b"abc")
        r = decrypt.decrypt_bytes(self.file(ok, short_iv, short_data, "nocolon"), self.priv)
        self.assertEqual(r.lines, ["fine"])
        self.assertEqual(r.bad_lines, [2, 3, 4])
        self.assertFalse(r.ok)
        self.assertTrue(any("line 2: undecryptable: iv under 16" in n for n in r.notes), r.notes)
        self.assertTrue(any("line 3: undecryptable: data under 16" in n for n in r.notes), r.notes)

    def test_empty_line_dropped_noted(self):
        raw = (self.kl + "\n" + data_line(KEY, IV, b"a") + "\n\n" + data_line(KEY, IV, b"b") + "\n").encode()
        r = decrypt.decrypt_bytes(raw, self.priv)
        self.assertEqual(r.lines, ["a", "b"])
        self.assertIn("1 empty line(s) dropped", r.notes)

    def test_wrong_key_fails_cleanly(self):
        with tempfile.TemporaryDirectory() as d:
            other, _ = make_pair(d)
            with self.assertRaises(decrypt.KeyError_):
                decrypt.decrypt_bytes(self.file(data_line(KEY, IV, b"a")), other)

    def test_junk_and_empty_files(self):
        for raw in (b"", b"\n", b"\x00\x00\x00", b"not base64 !!!\nfoo"):
            with self.assertRaises(decrypt.KeyError_, msg=raw):
                decrypt.decrypt_bytes(raw, self.priv)

    def test_cli(self):
        with tempfile.TemporaryDirectory() as d:
            src, out = os.path.join(d, "in"), os.path.join(d, "out")
            os.mkdir(src)
            with open(os.path.join(src, "a.csv"), "wb") as f:
                f.write(self.file(data_line(KEY, IV, b"hi")))
            with open(os.path.join(src, "b.csv"), "wb") as f:
                f.write(self.file("nocolon"))
            p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "decrypt.py"), "--key", self.priv,
                                "--in", src, "--out", out], capture_output=True, text=True)
            self.assertEqual(p.returncode, 1, p.stderr)
            with open(os.path.join(out, "a.csv"), "rb") as f:
                self.assertEqual(f.read(), b"hi")
            self.assertFalse(os.path.exists(os.path.join(out, "a.csv.notes.json")))
            self.assertTrue(os.path.exists(os.path.join(out, "b.csv.notes.json")))
            self.assertIn("1/2 files", p.stdout)


if __name__ == "__main__":
    unittest.main()
