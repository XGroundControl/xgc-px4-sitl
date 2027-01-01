# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
"""Check the public or development package metadata before building."""
import os
import re
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path

root = Path(__file__).resolve().parents[2]
os.chdir(root)
descriptor, = [p for p in (Path(".xgc2/product.yml"), Path(".xgc2/release.yml")) if p.is_file()]
metadata = descriptor.read_text()
runtime = Path("manifest/px4_runtime.yaml").read_text()


def field(text, key):
    return re.search(r"^" + key + r": +([^ \n]+)$", text, re.M).group(1)


version = field(metadata, "version")
assert version == field(runtime, "debian_version")
assert version.startswith(field(runtime, "px4_tag")[1:] + "-")
for suite in ("focal", "noble"):
    assert "    " + suite + ": " + version + "~" + suite + "\n" in metadata
assert "  distribution: focal,noble\n  distribution_architectures:\n    noble: [amd64]\n" in metadata
assert "  repository: XGroundControl/xgc-px4-sitl\n" in metadata
pkg = field(runtime, "package_name").replace("-gazebo-sim-px4-", "-px4-sitl-")
assert "  install:\n  - " + pkg + "\n  - " + field(runtime, "package_name") + "\n" in metadata
assert "  packages:\n  - " + pkg + "\n  - " + field(runtime, "package_name") + "\n" in metadata
assert ET.parse("package.xml").findtext("license") == "BSD-3-Clause"
assert re.fullmatch(r"[^ ]+@sha256:[0-9a-f]{64}", field(runtime, "docker_image"))
entries = Path("manifest/model-files.sha256").read_text().splitlines()
assert entries and any(x.endswith("  models/iris/model.config") for x in entries)
assert all(re.fullmatch(r"[0-9a-f]{64}  (models|worlds)/.+", x) for x in entries)
assert all("/matrice_100" not in x and "/r1_rover/" not in x for x in entries)
subprocess.run(["bash", "-ec", "source .xgc2/scripts/lib/copyright.sh\n"
                'require_sitl_notices "$PWD" "$1" "$2"', "check",
                field(runtime, "px4_commit"), field(runtime, "gazebo_commit")], check=True)
print("Checked", pkg, version, len(entries), "model inputs")

# Exercise the same model and transport as the launch file at instance zero.
launch = ET.parse("launch/iris.launch")
defaults = {x.get("name"): x.get("default") for x in launch.findall("arg")}
smoke = Path(".xgc2/scripts/check_gazebo_mavros_e2e.sh").read_text()
expected = defaults["px4_sim_model"].replace("$(arg vehicle)", "${MODEL}")
assert 'export PX4_SIM_MODEL="' + expected + '"' in smoke
ports = re.findall(r"str\(([0-9]+) \+ int\(arg\('ID'\)\)\)", defaults["fcu_url"])
assert len(ports) == 2
assert "fcu_url:=udp://:" + ports[0] + "@localhost:" + ports[1] in smoke
assert "accept connection" in smoke
assert "python3 - " + " ".join(ports) + " <<'PY_PORTS'" in smoke

# Verify XGC-owned package maintainer contacts without altering upstream notices.
root_maintainers = ET.parse("package.xml").getroot().findall("maintainer")
assert [(m.get("email"), (m.text or "").strip()) for m in root_maintainers] == [
    ("apt@xgroundcontrol.com", "XGroundControl Maintainers")
]
build_deb_text = Path(".xgc2/scripts/build_deb.sh").read_text(encoding="utf-8")
deb_maintainers = re.findall(r"^[ \t]*Maintainer:[ \t]*(.*)$", build_deb_text, re.M)
assert deb_maintainers == ["XGroundControl Maintainers <apt@xgroundcontrol.com>"]
inline_maintainers = re.findall(r'<maintainer email="([^"]+)">([^<]+)</maintainer>', build_deb_text)
assert inline_maintainers == [("apt@xgroundcontrol.com", "XGroundControl Maintainers")] * 2
