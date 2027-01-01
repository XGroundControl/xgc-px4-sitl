#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# Compile selected Gazebo plugins and package the signed Focal PX4 runtime.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHLIB_HELPER="$(cd "${SCRIPT_DIR}/.." && pwd)/compute-shlibdeps.sh"
source "$SCRIPT_DIR/../lib/manifest.sh"
[[ -z "${PX4_RUNTIME_MANIFEST:-}" ]]
ARCH="$(dpkg --print-architecture)"
VERSION="$(require_manifest_value debian_version)"
JOBS=2
if [[ $# != 2 || "$1" != --out-dir || "$2" != /* || "$ARCH" != amd64 ||
      ! "$VERSION" =~ ^1\.14\.4-[1-9][0-9]*$ ]]; then
  echo "Usage: $0 --out-dir /absolute/path (Noble amd64)" >&2
  exit 2
fi
OUT_DIR="$2"

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
FULL_VER="${VERSION}~noble"
RT_DEB="${OUT_DIR}/ros-noetic-xgc-px4-sitl-1-14_${FULL_VER}_${ARCH}.deb"
GZ_DEB="${OUT_DIR}/ros-noetic-xgc-gazebo-sim-px4-1-14_${FULL_VER}_${ARCH}.deb"
for output in "$RT_DEB" "$GZ_DEB"; do
  if [[ -e "$output" || -L "$output" ]]; then
    echo "Refusing to replace an existing package" >&2
    exit 2
  fi
done
WORK="$(mktemp -d "${TMPDIR:-/tmp}/build-noble-px4-114.XXXXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT

# Build against the Ubuntu Qt development packages.
export PATH="$(echo "$PATH" | tr ':' '\n' | grep -v '/opt/xgc/toolchains/qt' | paste -sd:)"
unset QT_PLUGIN_PATH QT_QPA_PLATFORM_PLUGIN_PATH XGC_QT_PATH

set +u
source /opt/ros/noetic/setup.bash
set -u

GAZEBO_PREFIX=/opt/ros/noetic/opt/gazebo
MULTIARCH="$(dpkg-architecture -qDEB_HOST_MULTIARCH 2>/dev/null || echo x86_64-linux-gnu)"
GAZEBO_LIB="${GAZEBO_PREFIX}/lib/${MULTIARCH}"
export CMAKE_PREFIX_PATH="${GAZEBO_PREFIX}:/opt/ros/noetic:/usr${CMAKE_PREFIX_PATH:+:${CMAKE_PREFIX_PATH}}"
export PKG_CONFIG_PATH="${GAZEBO_LIB}/pkgconfig${PKG_CONFIG_PATH:+:${PKG_CONFIG_PATH}}"
export LD_LIBRARY_PATH="${GAZEBO_LIB}:/opt/ros/noetic/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"

# Authenticate both packages inside the offline builder before extraction.
python3 -IB "$SCRIPT_DIR/verified_focal_inputs.py" --destination "$WORK/focal" --cache /inputs/focal
SRC_DIR="$WORK/sitl_gazebo"
"$SCRIPT_DIR/sources.sh" extract /inputs/sources "$SRC_DIR"
git -C "$SRC_DIR" apply --check "$SCRIPT_DIR/patches/0001-guard-sim-speed-factor.patch"
git -C "$SRC_DIR" apply "$SCRIPT_DIR/patches/0001-guard-sim-speed-factor.patch"

ENSURE_QT5="$WORK/ensure_qt5.cmake"
cat > "$ENSURE_QT5" <<'CMAKE'
find_package(Qt5 COMPONENTS Core Widgets REQUIRED)
if("${Qt5Core_DIR}" MATCHES "/opt/xgc/toolchains/qt")
  message(FATAL_ERROR "Gazebo plugins require the Ubuntu Qt5 toolchain")
endif()
CMAKE

TARGETS=(
  mav_msgs nav_msgs physics_msgs sensor_msgs std_msgs
  gazebo_airspeed_plugin gazebo_barometer_plugin gazebo_gps_plugin
  gazebo_groundtruth_plugin gazebo_imu_plugin gazebo_magnetometer_plugin
  gazebo_mavlink_interface gazebo_motor_model gazebo_multirotor_base_plugin
)

cmake -S "$SRC_DIR" -B "$WORK/build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_GSTREAMER_PLUGIN=OFF \
  -DBUILD_ROS2_PLUGINS=OFF \
  -DGENERATE_ROS_MODELS=OFF \
  -DCMAKE_PROJECT_mavlink_sitl_gazebo_INCLUDE="$ENSURE_QT5" \
  -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON \
  -DCMAKE_INSTALL_RPATH_USE_LINK_PATH=OFF \
  -DCMAKE_INSTALL_RPATH="\$ORIGIN:${GAZEBO_LIB}:${GAZEBO_PREFIX}/lib:/opt/ros/noetic/lib"
cmake --build "$WORK/build" -j"$JOBS" --target "${TARGETS[@]}"

mkdir -p "$WORK/rt_pkg" "$WORK/gz_pkg"
dpkg-deb -R "$WORK/focal/rt-focal.deb" "$WORK/rt_pkg"
readelf -p .rodata "$WORK/rt_pkg/opt/ros/noetic/share/px4_sitl_1_14/runtime/bin/px4" > "$WORK/px4_rodata.txt"
grep -q "1555f2bd2229544c43966ab5f94879c41d8e1e01" "$WORK/px4_rodata.txt"
cmake "-DPX4_EXECUTABLE=$WORK/rt_pkg/opt/ros/noetic/share/px4_sitl_1_14/runtime/bin/px4" \
  -P "$SCRIPT_DIR/clean-runtime-loader.cmake"
# The installed PX4 init.d-posix/rcS scales four loss timers with bc.
RT_DEPENDS="$("$SHLIB_HELPER" --stage "$WORK/rt_pkg" --pkg "ros-noetic-xgc-px4-sitl-1-14" --extra bc)"
echo "[px4-sitl-1-14] Computed Depends: $RT_DEPENDS"
sed -i "s/^Version:.*/Version: ${FULL_VER}/" "$WORK/rt_pkg/DEBIAN/control"
sed -i "s|^Depends:.*|Depends: ${RT_DEPENDS}|" "$WORK/rt_pkg/DEBIAN/control"
grep -Eq '^Depends: (.*, )?bc(, |$)' "$WORK/rt_pkg/DEBIAN/control"

dpkg-deb -R "$WORK/focal/gz-focal.deb" "$WORK/gz_pkg"
PLUGIN_DIR="$WORK/gz_pkg/opt/ros/noetic/lib/gazebo_sim_px4_1_14"
rm -f "$PLUGIN_DIR"/*.so
for tgt in "${TARGETS[@]}"; do
  so="$WORK/build/lib${tgt}.so"
  test -f "$so"
  dyn="$(readelf -d "$so")"
  if grep -qE "libprotobuf\.so\.17|libboost_thread\.so\.1\.71|/opt/xgc/toolchains/qt|/tmp/|/home/|/dev/shm/|/workspace/|/inputs/|/build/" <<<"$dyn"; then
    echo "ERROR: ABI/RUNPATH violation in $so" >&2
    exit 1
  fi
  cp -a "$so" "$PLUGIN_DIR/"
done

GZ_DEPENDS="$("$SHLIB_HELPER" --stage "$WORK/gz_pkg" --pkg "ros-noetic-xgc-gazebo-sim-px4-1-14" --libdir "$PLUGIN_DIR" --extra "python3, ros-noetic-xgc-gazebo-ros-pkgs, xgc-ros-noetic (>= 1.0.1-3~noble)")"
echo "[gazebo-sim-px4-1-14] Computed Depends: $GZ_DEPENDS"

INST_KB="$(du -ks "$WORK/gz_pkg" | awk '{print $1}')"
cat > "$WORK/gz_pkg/DEBIAN/control" <<CTRL
Package: ros-noetic-xgc-gazebo-sim-px4-1-14
Version: ${FULL_VER}
Section: misc
Priority: optional
Architecture: ${ARCH}
Conflicts: ros-noetic-xgc2-gazebo-sim-px4-1-14
Replaces: ros-noetic-xgc2-gazebo-sim-px4-1-14
Installed-Size: ${INST_KB}
Maintainer: XGroundControl Maintainers <apt@xgroundcontrol.com>
Depends: ${GZ_DEPENDS}
Suggests: ros-noetic-xgc-px4-sitl-1-14 (= ${FULL_VER})
Description: PX4 v1.14 Gazebo Classic backend for ROS Noetic (Ubuntu 24.04 Noble)
 Installs PX4 Gazebo Classic models, worlds, launch/spawn scripts, and
 Noble-compiled Gazebo Classic 11 plugins (with multi-vehicle speed-factor guard)
 for PX4-Autopilot v1.14.4.
CTRL

share="$WORK/gz_pkg/opt/ros/noetic/share/gazebo_sim_px4_1_14"
python3 -IB "$SCRIPT_DIR/../mesh_headers.py" "$share"
(cd "$share" && sha256sum --status --strict --check "$SCRIPT_DIR/../../../manifest/model-files.sha256")
for model in iris standard_vtol; do
  python3 -IB "$SCRIPT_DIR/../model_scope.py" --prefix "$WORK/gz_pkg/opt/ros/noetic" --suite noble --model "$model"
done
# Refresh checksums when a staged input contains them.
for stage in "$WORK/rt_pkg" "$WORK/gz_pkg"; do
  if [[ -f "$stage/DEBIAN/md5sums" ]]; then
    (cd "$stage" && find . -type f ! -path './DEBIAN/*' -printf '%P\0' | LC_ALL=C sort -z | xargs -0 -r md5sum > DEBIAN/md5sums)
  fi
done
# Finish both packages before exposing either to the output collector.
dpkg-deb --root-owner-group -Zxz --build "$WORK/rt_pkg" "$WORK/rt.deb"
dpkg-deb --root-owner-group -Zxz --build "$WORK/gz_pkg" "$WORK/gz.deb"
for role in rt gz; do
  deb="$WORK/$role.deb"
  [[ "$(dpkg-deb -f "$deb" Architecture)" == "$ARCH" ]]
  [[ "$(dpkg-deb -f "$deb" Version)" == "$FULL_VER" ]]
done
[[ "$(dpkg-deb -f "$WORK/rt.deb" Package)" == ros-noetic-xgc-px4-sitl-1-14 ]]
[[ "$(dpkg-deb -f "$WORK/gz.deb" Package)" == ros-noetic-xgc-gazebo-sim-px4-1-14 ]]
( set -C; cat "$WORK/rt.deb" > "$RT_DEB" )
( set -C; cat "$WORK/gz.deb" > "$GZ_DEB" )
echo "BUILT: $RT_DEB ($(stat -c%s "$RT_DEB") bytes)"
echo "BUILT: $GZ_DEB ($(stat -c%s "$GZ_DEB") bytes)"
