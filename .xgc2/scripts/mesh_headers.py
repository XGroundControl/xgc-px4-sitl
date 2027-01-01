#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
"""Remove a fixed metadata field in the two reviewed binary meshes."""
from hashlib import sha256
from pathlib import Path
import json
import os
import stat
import struct
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
NAMES = {f"models/{camera}/meshes/hokuyo_convex.stl" for camera in ("stereo_camera", "depth_camera")}


def require(condition):
    if not condition:
        raise ValueError("Unknown mesh input or non-staging path")


def digest(data):
    return sha256(data).hexdigest()


def clean(data, row):
    require(row["path"] in NAMES and row["bytes"] == len(data) == 84 + 50 * struct.unpack_from("<I", data, 80)[0])
    require(digest(data) == row["before"] and digest(data[80:]) == row["body"])
    result = data[:32] + b" " * 48 + data[80:]
    require(digest(result) == row["after"] and result[80:] == data[80:])
    return result


def process(root):
    require(root.is_absolute() and root == root.resolve(strict=True))
    require(str(root).endswith("/opt/ros/noetic/share/gazebo_sim_px4_1_14") and len(root.parts) > 6)
    plan = json.loads((ROOT / "manifest/mesh-cleanup.json").read_bytes())
    require(len(plan) == 2 and {r["path"] for r in plan} == NAMES)
    staged = []
    for row in plan:
        path = root / row["path"]
        require(path.resolve(strict=True) == path)
        info = path.lstat()
        require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and info.st_size == row["bytes"])
        staged.append((path, clean(path.read_bytes(), row), stat.S_IMODE(info.st_mode)))
    for path, result, mode in staged:
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
            f.write(result)
            os.fchmod(f.fileno(), mode)
            tmp = Path(f.name)
        try:
            os.replace(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)
    for p in root.rglob("*"):
        if p.suffix.lower() == ".stl":
            require(p.resolve(strict=True) == p and p.is_file())
            with p.open("rb") as stream:
                header = stream.read(80)
            require(b"/home/" not in header and b"/Users/" not in header)


if __name__ == "__main__":
    process(Path(sys.argv[1]))
