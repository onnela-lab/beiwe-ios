#!/usr/bin/env python3
"""Creates the fake-study RSA pair once; the private half never enters the repo.

Keys dir: <main checkout>/build/fakestudy/keys/ (env FAKESTUDY_KEYS overrides): private.pem, public.pem,
client_public_key.txt (bare base64 SPKI = the study's client_public_key, same transform as the backend's
libs/rsa.py prepare_X509_key_for_java). The public half is also written to fixtures/fakestudy_public_key.txt
(the only committed file). Stdlib + openssl only.

usage: python3 -I tests/fakestudy/keygen.py [--force]
"""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURE = os.path.join(HERE, "fixtures", "fakestudy_public_key.txt")


def keys_dir() -> str:
    if os.environ.get("FAKESTUDY_KEYS"):
        return os.path.abspath(os.environ["FAKESTUDY_KEYS"])
    # worktrees get deleted, so anchor on the main checkout: parent of the shared .git dir
    common = subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], cwd=HERE,
                            capture_output=True, text=True, check=True).stdout.strip()
    return os.path.join(os.path.dirname(common), "build", "fakestudy", "keys")


def keys_dir_problem(d: str):
    """Why this dir must not hold the private key, or None. A dir inside a git tree has to be ignored and hold
    no tracked file; outside any git tree is fine."""
    base = d
    while not os.path.isdir(base):
        base = os.path.dirname(base)
    git = ["git", "-C", base]
    if subprocess.run([*git, "rev-parse", "--show-toplevel"], capture_output=True).returncode:
        return None
    tracked = subprocess.run([*git, "ls-files", "--", d], capture_output=True, text=True).stdout.strip()
    if tracked:
        return f"{d} holds tracked files ({tracked.splitlines()[0]})"
    if subprocess.run([*git, "check-ignore", "-q", "--", os.path.join(d, "private.pem")],
                      capture_output=True).returncode:
        return f"{d} is inside a git tree and not ignored by it"
    return None


def openssl(*args: str) -> bytes:
    return subprocess.run(["openssl", *args], capture_output=True, check=True).stdout


def bare_spki(public_pem: str) -> str:
    # drop first and last PEM lines, join the body
    return "".join(public_pem.strip().split("\n")[1:-1])


def main() -> int:
    force = "--force" in sys.argv[1:]
    d = keys_dir()
    problem = keys_dir_problem(d)
    if problem:
        print(f"keygen: refusing: {problem}; the private key must stay untracked and ignored", file=sys.stderr)
        return 2
    priv, pub, bare = (os.path.join(d, n) for n in ("private.pem", "public.pem", "client_public_key.txt"))
    if os.path.exists(priv) and not force:
        print(f"keys exist in {d}; not overwriting. To regenerate: python3 -I tests/fakestudy/keygen.py --force")
        return 0
    os.makedirs(d, exist_ok=True)
    pem = openssl("genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048")
    fd = os.open(priv, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(pem)
    pub_pem = subprocess.run(["openssl", "rsa", "-in", priv, "-pubout"], capture_output=True, check=True).stdout.decode()
    with open(pub, "w") as f:
        f.write(pub_pem)
    for path in (bare, FIXTURE):
        with open(path, "w") as f:
            f.write(bare_spki(pub_pem) + "\n")
    print(f"keys written to {d} (private.pem stays untracked)")
    print(f"public fixture (commit this): {FIXTURE}")
    print("regenerate: python3 -I tests/fakestudy/keygen.py --force")
    return 0


if __name__ == "__main__":
    sys.exit(main())
