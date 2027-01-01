#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
"""Stage the reviewed Focal PX4 pair, never executing or extracting its payload."""
import argparse
import contextlib
import datetime
import email.utils
import gzip
import hashlib
import http.client
import json
import os
from pathlib import Path
import ssl
import subprocess
import tempfile

HOST = "apt.xgroundcontrol.com"
ORIGIN = "https://" + HOST
KEY_SHA256 = "8dfe063f8ac11b6d2b224a86abb4f7fa3da2e3ccc95a27d57279313f532c8510"
SIGNER = "2A8E11B36F56D307ADF626D85E5FDC30979EA43F"
INDEX = "main/binary-amd64/Packages"
VERSION = "1.14.4-26"
# Require a new review when the Focal input changes. The Noble revision is independent.
PAIR = {
    "ros-noetic-xgc-px4-sitl-1-14": (
        "rt-focal.deb", 10661692, "0f14760abbe977bfbc745e4f8facef0f67d48c00630c6c133973fadc8081d15f"),
    "ros-noetic-xgc-gazebo-sim-px4-1-14": (
        "gz-focal.deb", 87906996, "caf38f1e559fffbeb596ed19e25cdee56eab8fd38d99d058e5c074428500fea5"),
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


@contextlib.contextmanager
def reader(cache, name, relative):
    if cache is not None:
        file = cache / name
        require(file.is_file() and not file.is_symlink(), "Missing or linked offline input: " + name)
        with file.open("rb") as f:
            yield f
        return
    # A fixed HTTPS origin, without ambient credentials, proxies or redirects.
    with contextlib.closing(http.client.HTTPSConnection(
            HOST, timeout=60, context=ssl.create_default_context())) as con:
        con.request("GET", "/" + relative, headers={"Accept-Encoding": "identity"})
        with con.getresponse() as response:
            require(response.status == 200 and response.getheader("Content-Encoding", "identity") == "identity",
                    f"Unexpected HTTPS response for {name} ({response.status})")
            yield response


def receive(cache, folder, name, path, limit, expected=None):
    sha = hashlib.sha256()
    total = 0
    with reader(cache, name, path) as source, (folder / name).open("xb") as dst:
        while True:
            chunk = source.read(256 * 1024)
            if not chunk:
                break
            total += len(chunk)
            require(total <= limit, "Oversized input: " + name)
            dst.write(chunk)
            sha.update(chunk)
    actual = total, sha.hexdigest()
    require(total > 0 and (expected is None or actual == expected), "Size or SHA256 mismatch: " + name)
    return actual


def fields(stanza):
    result = {}
    key = None
    for line in stanza.splitlines():
        if line.startswith((" ", "\t")):
            require(key is not None, "Unbound control continuation")
            result[key] += "\n" + line
        else:
            key, colon, value = line.partition(":")
            require(colon and key and key not in result, "Malformed or duplicate control field")
            result[key] = value.strip()
    return result


def release(folder, suite="focal"):
    require(suite in {"focal", "noble"}, "Unsupported suite")
    ring = folder / "keyring.gpg"
    require(hashlib.sha256(ring.read_bytes()).hexdigest() == KEY_SHA256, "Unapproved archive keyring")
    result = subprocess.run(
        ["/usr/bin/gpgv", "--homedir", str(folder), "--keyring", str(ring), "--output", "-", "--status-fd", "2",
         str(folder / (suite + ".InRelease"))], capture_output=True, env={"PATH": "/usr/bin:/bin", "LC_ALL": "C"})
    status = [line.split() for line in result.stderr.decode("utf-8", "replace").splitlines()
              if line.startswith("[GNUPG:] VALIDSIG ")]
    require(result.returncode == 0 and len(status) == 1 and len(status[0]) >= 10 and
            status[0][2] == SIGNER and
            status[0][9] in {"8", "9", "10"}, suite + " InRelease signature or signer mismatch")
    record = fields(result.stdout.decode("utf-8").strip())
    require(record["Origin"] == "XGC2" and record["Suite"] == record["Codename"] == suite and
            "main" in record["Components"].split() and "amd64" in record["Architectures"].split(),
            "Unexpected APT suite, component or architecture")
    now = datetime.datetime.now(datetime.timezone.utc)
    require(email.utils.parsedate_to_datetime(record["Date"]) <= now + datetime.timedelta(minutes=10),
            "Future InRelease")
    if "Valid-Until" in record:
        require(email.utils.parsedate_to_datetime(record["Valid-Until"]) >= now, "Expired InRelease")
    checks = {}
    for line in record["SHA256"].strip().splitlines():
        digest, size, name = line.split()
        require(name not in checks and size.isdecimal(), "Duplicate or malformed index record")
        checks[name] = int(size), digest
    return checks


def packages(folder, checks):
    limit, expected = checks[INDEX]
    require(0 < limit <= 64 * 1024 * 1024, "Oversized package index")
    with gzip.open(folder / "focal-amd64.gz", "rb") as source:
        unpacked = source.read(limit + 1)
    require(len(unpacked) == limit and hashlib.sha256(unpacked).hexdigest() == expected,
            "Uncompressed index differs from InRelease")
    selected = {}
    for stanza in unpacked.decode("utf-8").strip().split("\n\n"):
        record = fields(stanza)
        package = record["Package"]
        if package not in PAIR or record["Version"] != VERSION:
            continue
        require(package not in selected, "Ambiguous package record")
        _, size, digest = PAIR[package]
        path = f"pool/focal/main/r/{package}/{package}_{VERSION}_amd64.deb"
        require(record["Architecture"] == "amd64" and record["Filename"] == path and
                record["Size"] == str(size) and record["SHA256"] == digest,
                "Unreviewed PX4 input metadata: " + package)
        selected[package] = path
    require(selected.keys() == PAIR.keys(), "Missing the reviewed pair in the signed index")
    return selected


def stage(destination, cache=None):
    require(not os.path.lexists(destination), "Use a fresh destination")
    with tempfile.TemporaryDirectory(dir=destination.parent) as base:
        folder = Path(base).resolve()
        metadata = {}
        for name, rel in (("keyring.gpg", "xgc2-archive-keyring.gpg"),
                          ("focal.InRelease", "dists/focal/InRelease")):
            metadata[name] = receive(cache, folder, name, rel, 1024 * 1024)
        checks = release(folder)
        metadata["focal-amd64.gz"] = receive(
            cache, folder, "focal-amd64.gz", "dists/focal/" + INDEX + ".gz", 16 * 1024 * 1024, checks[INDEX + ".gz"])
        for package, path in packages(folder, checks).items():
            name, size, digest = PAIR[package]
            metadata[name] = receive(cache, folder, name, path, size, (size, digest))
            got = subprocess.check_output(
                ["/usr/bin/dpkg-deb", "-f", folder / name, "Package", "Version", "Architecture"], text=True)
            require(fields(got) == {"Package": package, "Version": VERSION, "Architecture": "amd64"},
                    "Package control identity mismatch: " + package)
        receipt = dict(origin=ORIGIN, suite="focal", signer=SIGNER, version=VERSION, arch="amd64",
                       files={k: dict(size=v[0], sha256=v[1]) for k, v in metadata.items()})
        (folder / "verified.json").write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n")
        folder.rename(destination)
        return receipt


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--destination", type=Path, required=True)
    parser.add_argument("--cache", type=Path, help="Verify this complete offline set instead of using HTTPS")
    args = parser.parse_args()
    try:
        require(os.environ.get("APT_BASE", ORIGIN).rstrip("/") == ORIGIN, "Unapproved APT origin")
        print(json.dumps(stage(args.destination, args.cache), sort_keys=True))
    except (OSError, ValueError, KeyError, EOFError, http.client.HTTPException, subprocess.SubprocessError) as exc:
        raise SystemExit(f"Focal PX4 verification failed: {exc}") from None
