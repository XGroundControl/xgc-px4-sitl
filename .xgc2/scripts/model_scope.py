#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
"""Check static SDF plugin and model dependencies. This is not a simulator run."""
import argparse
import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def parse(raw):
    if b"<!DOCTYPE" in raw or len(raw) > 4 * 1024 * 1024:
        raise ValueError("unexpected SDF structure")
    # Some upstream files place a license comment before the XML declaration.
    document = ET.fromstring(re.sub(br"<!--.*?-->", b"", raw, flags=re.S).strip())
    plugins = {element.attrib["filename"] for element in document.iter("plugin")}
    models = set()
    for uri in document.findall(".//include/uri"):
        value = (uri.text or "").strip()
        if not re.fullmatch(r"model://[a-zA-Z0-9_.-]+(?:/.*)?", value):
            raise ValueError("unsupported model reference")
        models.add(value[8:].split("/")[0])
    return dict(models=sorted(models), plugins=sorted(plugins))


def closure(records, plugins):
    groups = {}
    for path, refs in records.items():
        key = Path(path).parts[1]
        row = groups.setdefault(key, {"plugins": set(), "models": set()})
        for kind in row:
            row[kind].update(refs[kind])
    result = {}
    for model in sorted(groups):
        pending, seen, unavailable = [model], set(), set()
        while pending:
            name = pending.pop()
            if name in seen:
                continue
            seen.add(name)
            if name not in groups:
                unavailable.add("model://" + name)
            else:
                current = groups[name]
                unavailable.update(current["plugins"] - plugins)
                pending.extend(current["models"] - seen)
        result[model] = sorted(unavailable)
    return result


def check(records, plugins, expected, requested=None):
    result = closure(records, plugins)
    if result != expected:
        raise ValueError("model dependencies differ from the reviewed package")
    if requested is not None:
        if requested not in result:
            raise ValueError("unknown model")
        if result[requested]:
            raise ValueError("missing requirements for " + requested + ": " + ", ".join(result[requested]))
    return {"models": len(result), "sdf": len(records), "resolved": sum(not v for v in result.values())}


def verify_asset_set(root):
    approved = (ROOT / "manifest/model-files.sha256").read_text().splitlines()
    names = [entry.split("  ", 1)[1] for entry in approved]
    if len(names) != 405 or len(set(names)) != len(names):
        raise ValueError("Invalid asset inventory")
    found = []
    for group in ("models", "worlds"):
        base = root / group
        if base.resolve(strict=True) != base:
            raise ValueError("Unexpected model root")
        for path in base.rglob("*"):
            if path.is_symlink() or not (path.is_dir() or path.is_file()):
                raise ValueError("Unsupported model entry")
            if path.is_file():
                found.append(str(path.relative_to(root)))
    if sorted(found) != sorted(names):
        raise ValueError("Unexpected or missing simulation asset")
    import subprocess
    subprocess.run(["sha256sum", "--check", "--strict", "--status",
                    ROOT / "manifest/model-files.sha256"], cwd=root, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", required=True, type=Path)
    parser.add_argument("--suite", required=True, choices=["focal", "noble"])
    parser.add_argument("--model", help="require this model and its nested plugin references")
    parser.add_argument("--check-providers", action="store_true", help="also require the installed external providers")
    args = parser.parse_args()
    root = args.prefix / "share/gazebo_sim_px4_1_14"
    folder = args.prefix / "lib/gazebo_sim_px4_1_14"
    locked = json.loads((ROOT / "manifest/model-scope.json").read_text())[args.suite]
    verify_asset_set(root)
    files = sorted((root / "models").rglob("*.sdf"))
    if not files or any(p.resolve(strict=True) != p or not p.is_file() for p in files):
        raise ValueError("unavailable or linked SDF file")
    records = {str(p.relative_to(root)): parse(p.read_bytes()) for p in files}
    plugins = {p.name for p in folder.glob("*.so") if p.is_file() and p.resolve(strict=True) == p}
    expected = json.loads((ROOT / "manifest/plugins.json").read_text())[args.suite]
    if sorted(plugins) != expected:
        raise ValueError("unapproved plugin inventory")
    available = set(locked["external"])
    if args.check_providers:
        import subprocess
        triple = subprocess.check_output(["dpkg-architecture", "-qDEB_HOST_MULTIARCH"], text=True).strip()
        gazebo = (args.prefix / "opt/gazebo" if args.suite == "noble" else Path("/usr"))
        paths = [args.prefix / "lib", gazebo / "lib" / triple / "gazebo-11/plugins"]
        missing = [name for name in available if not any((base / name).is_file() for base in paths)]
        if missing:
            raise ValueError("external provider not installed: " + ", ".join(sorted(missing)))
    report = check(records, plugins | available, locked["missing"], args.model)
    print(json.dumps(dict(report, checked_external=args.check_providers, dynamic=False), sort_keys=True))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, ET.ParseError) as exc:
        sys.exit(str(exc))
