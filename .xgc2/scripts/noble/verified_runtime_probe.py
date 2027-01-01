#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
"""Verify the runtime test provider independently of compilation."""
import argparse
import gzip
import hashlib
import json
from pathlib import Path
import re
import runpy
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
helpers = runpy.run_path(str(HERE / "verified_focal_inputs.py"))
for_name = helpers["fields"]
require = helpers["require"]
INDEX = helpers["INDEX"]
EXPECTED = {"package": "ros-noetic-xgc-gazebo-ros-pkgs", "version": "2.9.3-3~noble",
            "suite": "noble", "architecture": "amd64"}


def approved(spec):
    require(set(spec) == set(EXPECTED) | {"sha256", "size"} and
            all(spec[key] == value for key, value in EXPECTED.items()), "Unexpected probe identity")
    sha, size = spec["sha256"], spec["size"]
    require(isinstance(sha, str) and re.fullmatch("[0-9a-f]{64}", sha) and len(set(sha)) > 3
            and type(size) is int and 0 < size <= 256 * 1024 * 1024,
            "Missing reviewed Noble runtime package size or checksum")
    return size, sha


def select(data, spec):
    size, sha = approved(spec)
    name, version = spec["package"], spec["version"]
    filename = f"{name}_{version}_amd64.deb"
    path = f"pool/noble/main/r/{name}/{filename}"
    records = []
    for stanza in data.decode("utf-8").strip().split("\n\n"):
        entry = for_name(stanza)
        if entry["Package"] == name and entry["Version"] == version:
            records.append(entry)
    require(len(records) == 1, "The signed runtime provider is unavailable or ambiguous")
    row = records[0]
    require(row["Architecture"] == "amd64" and row["Filename"] == path and
            row["Size"] == str(size) and row["SHA256"] == sha, "Runtime input differs from approval")
    return path, filename


def stage(destination, cache, spec):
    identity = approved(spec)
    require(not destination.exists() and not destination.is_symlink(), "Need a new probe location")
    with tempfile.TemporaryDirectory(dir=destination.parent) as work:
        folder = Path(work).resolve()
        receive = helpers["receive"]
        for name, path in [("keyring.gpg", "xgc2-archive-keyring.gpg"),
                           ("noble.InRelease", "dists/noble/InRelease")]:
            receive(cache, folder, name, path, 1024 * 1024)
        checks = helpers["release"](folder, suite="noble")
        receive(cache, folder, "noble-amd64.gz", "dists/noble/" + INDEX + ".gz",
                16 * 1024 * 1024, checks[INDEX + ".gz"])
        size, sha = checks[INDEX]
        require(0 < size <= 64 * 1024 * 1024, "Unexpected signed index length")
        with gzip.open(folder / "noble-amd64.gz", "rb") as stream:
            data = stream.read(size + 1)
        require(len(data) == size and hashlib.sha256(data).hexdigest() == sha,
                "Uncompressed runtime index differs from signature")
        path, filename = select(data, spec)
        receive(cache, folder, filename, path, identity[0], identity)
        meta = subprocess.check_output(["/usr/bin/dpkg-deb", "-f", folder / filename,
                                        "Package", "Version", "Architecture"], text=True)
        require(for_name(meta) == {"Package": spec["package"], "Version": spec["version"],
                                  "Architecture": spec["architecture"]}, "Unexpected runtime control fields")
        folder.rename(destination)


if __name__ == "__main__":
    arg = argparse.ArgumentParser()
    arg.add_argument("--destination", type=Path)
    arg.add_argument("--cache", type=Path)
    args = arg.parse_args()
    path = HERE.parents[2] / "manifest/noble-verification.json"
    require(path.resolve(strict=True) == path, "Unexpected runtime verification path")
    spec = json.loads(path.read_text())
    approved(spec)
    if args.destination:
        stage(args.destination, args.cache, spec)
