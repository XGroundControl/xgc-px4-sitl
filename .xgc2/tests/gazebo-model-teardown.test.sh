#!/usr/bin/env bash
set -euo pipefail

# Run after the normal patched PX4/Gazebo source build, for example:
# .xgc2/tests/gazebo-model-teardown.test.sh \
#   --source-dir "$PX4_DIR/Tools/sitl_gazebo" \
#   --build-dir "$PX4_DIR/build/px4_sitl_default/build_gazebo"
# The test calls the actual compiled plugin's OnUpdate and request callback.
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_DIR=""
BUILD_DIR=""
GAZEBO_PORT=11361
while [[ $# -gt 0 ]]; do
  case "$1" in
    --source-dir) SOURCE_DIR="$2"; shift 2 ;;
    --build-dir) BUILD_DIR="$2"; shift 2 ;;
    --gazebo-port) GAZEBO_PORT="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
test -f "${SOURCE_DIR}/include/gazebo_mavlink_interface.h"
test -f "${BUILD_DIR}/libgazebo_mavlink_interface.so"
[[ "${GAZEBO_PORT}" =~ ^[0-9]+$ ]] && (( GAZEBO_PORT > 1024 && GAZEBO_PORT < 65536 && GAZEBO_PORT != 11345 ))
python3 - "${GAZEBO_PORT}" <<'PY'
import socket, sys
with socket.socket() as probe:
    probe.bind(("127.0.0.1", int(sys.argv[1])))
PY
ARTIFACT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/xgc2-model-teardown-test.XXXXXX")"
cat >"${ARTIFACT_DIR}/world.sdf" <<'SDF'
<sdf version="1.6"><world name="model_teardown_regression"><physics name="ode" type="ode"/></world></sdf>
SDF
timeout --kill-after=5s 60s "${CXX:-g++}" -std=c++14 -O0 \
  "${TEST_DIR}/gazebo-model-teardown.test.cpp" -o "${ARTIFACT_DIR}/test" \
  -I"${SOURCE_DIR}/include" -I"${BUILD_DIR}" -I/opt/ros/noetic/include \
  -I/usr/include/eigen3 -I/usr/include/gazebo-11/gazebo/msgs \
  $(pkg-config --cflags gazebo) -L"${BUILD_DIR}" -lgazebo_mavlink_interface \
  $(pkg-config --libs gazebo) -pthread >"${ARTIFACT_DIR}/compile.log" 2>&1
export GAZEBO_MASTER_URI="http://127.0.0.1:${GAZEBO_PORT}"
export LD_LIBRARY_PATH="${BUILD_DIR}:${LD_LIBRARY_PATH:-}"
set +e
timeout --kill-after=5s 20s "${ARTIFACT_DIR}/test" "${ARTIFACT_DIR}/world.sdf" \
  >"${ARTIFACT_DIR}/result.log" 2>&1
status=$?
set -e
cat "${ARTIFACT_DIR}/result.log"
echo "Model teardown regression artifacts: ${ARTIFACT_DIR}"
exit "${status}"
