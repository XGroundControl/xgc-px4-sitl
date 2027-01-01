#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
"""Normalize only the reviewed Focal staging layout after the source check."""
from pathlib import Path
import hashlib
import json
import os
import re
import stat
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
PREFIX = "/workspace/work/PX4-Autopilot/build/px4_sitl_default"
MACHINE = {"amd64": ("Advanced Micro Devices X86-64", "x86_64-linux-gnu"),
           "arm64": ("AArch64", "aarch64-linux-gnu")}
PLUGINS = json.loads((ROOT / "manifest/plugins.json").read_text())["focal"]


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def readelf(path, *args):
    return subprocess.check_output(["readelf", "-W", *args, path], text=True,
                                   errors="replace", env={"PATH": "/usr/bin:/bin", "LC_ALL": "C"})


def inspect(path, arch):
    require(path.is_absolute() and path.resolve(strict=True) == path, "linked input")
    st = path.stat()
    require(stat.S_ISREG(st.st_mode) and st.st_nlink == 1, "expected a single staged ELF")
    header = readelf(path, "-h")
    require(arch in MACHINE and re.search(r"Machine:\s+" + re.escape(MACHINE[arch][0]) + r"\s*$",
                                         header, re.M), "wrong ELF machine")
    dynamic = readelf(path, "-d")
    deps = re.findall(r"\((SONAME|NEEDED)\).+?\[([^\]]+)\]", dynamic)
    require(deps and not any("/" in name for _, name in deps), "unexpected dependency path")
    paths = re.findall(r"\((RUNPATH|RPATH)\).+?\[([^\]]*)\]", dynamic)
    sections = {}
    with path.open("rb") as stream:
        for section, off, size in re.findall(
                r"\]\s+(\.text|\.rodata)\s+\S+\s+\S+\s+(\w+)\s+(\w+)", readelf(path, "-S")):
            stream.seek(int(off, 16))
            body = stream.read(int(size, 16))
            require(len(body) == int(size, 16) and body, "unexpected section")
            sections[section] = hashlib.sha256(body).hexdigest()
    require(set(sections) == {".text", ".rodata"}, "missing code or data")
    return paths, (deps, sections, stat.S_IMODE(st.st_mode))


def deployment(name, arch, paths):
    require(arch in MACHINE and len(paths) == 1 and paths[0][0] == "RUNPATH",
            "expected one reviewed RUNPATH")
    old = paths[0][1]
    if name == "px4":
        require(old == PREFIX + "/external/Install/lib", "unreviewed runtime loader path")
        return ""
    require(name in PLUGINS, "unreviewed plugin")
    system = "/usr/lib/" + MACHINE[arch][1] + "/gazebo-11/plugins"
    if name == "libOpticalFlow.so":
        require(old in (system, system + ":"), "unreviewed OpticalFlow loader path")
        return system
    build = PREFIX + "/build_gazebo-classic"
    values = [system, build]
    if name == "libgazebo_opticalflow_plugin.so":
        values.append(build + "/OpticalFlow")
    values.append("/opt/ros/noetic/lib")
    require(old in (":".join(values), ":".join(values) + ":"), "unreviewed plugin loader path")
    return "$ORIGIN:" + system + ":/opt/ros/noetic/lib"


def clean(path, arch):
    paths, before = inspect(path, arch)
    new = deployment(path.name, arch, paths)
    if path.name != "px4":
        require([s for tag, s in before[0] if tag == "SONAME"] == [path.name], "unexpected plugin SONAME")
    else:
        require("1555f2bd2229544c43966ab5f94879c41d8e1e01" in readelf(path, "-p", ".rodata"),
                "unreviewed PX4 source")
    mode = "plugin" if new else "runtime"
    if paths[0][1] != new:
        subprocess.run(["cmake", "-DINPUT=" + str(path), "-DOLD_PATH=" + paths[0][1],
                        "-DNEW_PATH=" + new, "-DMODE=" + mode, "-P", HERE / "lib/deployment-rpath.cmake"],
                       check=True, stdout=subprocess.DEVNULL)
    final, after = inspect(path, arch)
    require(final == ([("RUNPATH", new)] if new else []) and before == after, "ELF contract changed")
    return new, before


def main(root, arch):
    require(root.resolve(strict=True) == root and root.name == "noetic", "unexpected ROS staging path")
    require(len(root.parts) > 4 and root.parent.name == "ros" and root.parents[1].name == "opt",
            "expected a staged ROS prefix")
    control = root.parents[2] / "DEBIAN/control"
    require(control.is_file() and control.resolve(strict=True) == control, "expected a staged package")
    lib = root / "lib/gazebo_sim_px4_1_14"
    if lib.exists():
        require(sorted(p.name for p in lib.glob("*.so*")) == PLUGINS, "plugin inventory differs")
        for name in PLUGINS:
            clean(lib / name, arch)
    else:
        clean(root / "share/px4_sitl_1_14/runtime/bin/px4", arch)


if __name__ == "__main__":
    main(Path(sys.argv[1]), sys.argv[2])
