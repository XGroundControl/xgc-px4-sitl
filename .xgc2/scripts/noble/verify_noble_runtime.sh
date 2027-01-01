#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# Invoked only in the second offline container.
set -euo pipefail
cd /project
source .xgc2/scripts/lib/manifest.sh
source .xgc2/scripts/lib/copyright.sh
runtime=ros-noetic-xgc-px4-sitl-1-14
gazebo=ros-noetic-xgc-gazebo-sim-px4-1-14
provider=ros-noetic-xgc-gazebo-ros-pkgs
revision="$(require_manifest_value debian_version)~noble"
probe_version=2.9.3-3~noble
arch="$(dpkg --print-architecture)"
[[ "$arch" == amd64 && ! -e /inputs ]]
for package in "$runtime" "$gazebo" "$provider"; do
  if dpkg-query -W -f='${db:Status-Status}\n' "$package" 2>/dev/null | grep -qx installed; then
    echo "Runtime verifier requires a clean image" >&2
    exit 1
  fi
done
python3 -IB .xgc2/scripts/noble/verified_runtime_probe.py --cache /probe --destination /tmp/provider
dpkg -i "/tmp/provider/${provider}_${probe_version}_${arch}.deb"
dpkg -i "/packages/${runtime}_${revision}_${arch}.deb" "/packages/${gazebo}_${revision}_${arch}.deb"
apt-get check
for package in "$runtime" "$gazebo"; do
  [[ "$(dpkg-query -W -f='${db:Status-Status} ${Version} ${Architecture}' "$package")" == "installed $revision $arch" ]]
done
rt_depends="$(dpkg-query -W -f='${Depends}' "$runtime")"
grep -Eq '(^|, )bc(, |$)' <<<"$rt_depends"
check_installed_sitl_notices "$PWD" / "$runtime" "$gazebo"
set +u
source /opt/ros/noetic/setup.bash
set -u
prefix=/opt/ros/noetic
for package in px4_sitl_1_14 gazebo_sim_px4_1_14; do
  [[ "$(rospack find "$package")" == "$prefix/share/$package" ]]
done
px4_bin="$prefix/share/px4_sitl_1_14/runtime/bin/px4"
px4_dyn="$(LC_ALL=C readelf -W -d "$px4_bin")"
if grep -Eq '\((RPATH|RUNPATH)\)' <<<"$px4_dyn"; then
  echo "Unexpected RPATH/RUNPATH on installed PX4 runtime" >&2
  exit 1
fi
printf '%s  %s\n' 3bdc61167678e5524f82e0df5c8d8c42863346585a1d519075c95ef73390a2a7 "$px4_bin" | sha256sum --check --strict --status -
rcs="$prefix/share/px4_sitl_1_14/runtime/etc/init.d-posix/rcS"
python3 -IB - "$rcs" <<'PY_BC'
import re, subprocess, sys
text = open(sys.argv[1], encoding="utf-8").read()
exprs = re.findall(r"\$\(\s*echo\s+([^\n|]+)\|\s*bc\s*\)", text)
if len(exprs) < 4:
    raise SystemExit("missing expected bc timer expressions in rcS")
for raw in exprs:
    out = subprocess.check_output(["sh", "-c", f"PX4_SIM_SPEED_FACTOR=2; echo {raw} | bc"], text=True).strip()
    if not out or float(out) <= 0:
        raise SystemExit(f"invalid bc evaluation for {raw!r}: {out!r}")
PY_BC
.xgc2/scripts/check_px4_runtime.sh "$prefix/share/px4_sitl_1_14/runtime"
for model in iris standard_vtol; do
  python3 -IB .xgc2/scripts/model_scope.py --prefix "$prefix" --suite noble --check-providers --model "$model"
done
for plugin in "$prefix"/lib/gazebo_sim_px4_1_14/*.so; do
  linked="$(LC_ALL=C ldd "$plugin")"
  if grep -Fq 'not found' <<<"$linked"; then
    echo "Missing shared library for ${plugin##*/}" >&2
    exit 1
  fi
  dyn="$(LC_ALL=C readelf -W -d "$plugin")"
  if grep -Eq '/workspace/|/tmp/|/home/|/dev/shm/|/inputs/|/build/|/opt/xgc/toolchains/qt|\[(:|.*::|.*:)\]' <<<"$dyn"; then
    echo "Forbidden loader search path in ${plugin##*/}" >&2
    exit 1
  fi
done
