#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

RUNTIME_ROOT="${PX4_SITL_RUNTIME_ROOT:-}"
GAZEBO_ROOT="${SITL_GAZEBO_CLASSIC_ROOT:-}"
WORK_DIR="${PX4_SITL_WORK_DIR:-/tmp/px4_sitl_e2e}"
MODEL="${PX4_SIM_MODEL:-iris}"
TIMEOUT_S="${PX4_E2E_TIMEOUT_S:-90}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --runtime-root)
      RUNTIME_ROOT="$2"
      shift 2
      ;;
    --gazebo-root)
      GAZEBO_ROOT="$2"
      shift 2
      ;;
    --work-dir)
      WORK_DIR="$2"
      shift 2
      ;;
    --model)
      MODEL="$2"
      shift 2
      ;;
    --timeout)
      TIMEOUT_S="$2"
      shift 2
      ;;
    *)
      echo "unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -z "${RUNTIME_ROOT}" || ! -x "${RUNTIME_ROOT}/bin/px4" ]]; then
  echo "--runtime-root is required and must contain bin/px4" >&2
  exit 1
fi

MODEL="${MODEL#gazebo-classic_}"
if [[ -z "$GAZEBO_ROOT" || ! -d "$GAZEBO_ROOT/models" ]]; then
  echo "--gazebo-root must point to the Gazebo share or staging directory" >&2
  exit 1
fi
PLUGIN_DIR="$GAZEBO_ROOT/lib"
if [[ ! -d "$PLUGIN_DIR" ]]; then
  PLUGIN_DIR="$GAZEBO_ROOT/../../lib/$(basename "$GAZEBO_ROOT")"
fi
test -s "$PLUGIN_DIR/libgazebo_mavlink_interface.so"
[[ "$MODEL" =~ ^[[:alnum:]_][-[:alnum:]_]*$ && "$TIMEOUT_S" =~ ^[1-9][0-9]*$ ]] || {
  echo "invalid model name or timeout" >&2
  exit 1
}

test -f "${GAZEBO_ROOT}/worlds/empty.world"
test -f "${GAZEBO_ROOT}/models/${MODEL}/${MODEL}.sdf"

# shellcheck disable=SC1091
set +u
source /opt/ros/noetic/setup.bash
set -u

# Keep the smoke test on loopback and refuse to use an existing session.
unset ROS_HOSTNAME
export ROS_IP=127.0.0.1 ROS_MASTER_URI=http://127.0.0.1:11311
export GAZEBO_IP=127.0.0.1 GAZEBO_MASTER_URI=http://127.0.0.1:11345
export GAZEBO_MODEL_DATABASE_URI=""
python3 - 14540 14580 <<'PY_PORTS'
import socket
import sys
for kind, ports in ((socket.SOCK_STREAM, (11311, 11345, 4560)),
                    (socket.SOCK_DGRAM, map(int, sys.argv[1:]))):
    for port in ports:
        with socket.socket(socket.AF_INET, kind) as probe:
            try:
                probe.bind(("127.0.0.1", port))
            except OSError as exc:
                raise SystemExit(f"Local test port {port} unavailable: {exc}")
PY_PORTS

mkdir -p -- "$WORK_DIR"
RUN_DIR="$(mktemp -d "$WORK_DIR/sitl.XXXXXXXX")"
LOG_DIR="$(mktemp -d)"
PIDS=()

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  local pid alive i
  for pid in "${PIDS[@]}"; do
    kill -TERM -- "-$pid" 2>/dev/null || true
  done
  for ((i=0; i<50; i++)); do
    alive=0
    for pid in "${PIDS[@]}"; do
      if kill -0 -- "-$pid" 2>/dev/null; then alive=1; fi
    done
    (( alive )) || break
    sleep 0.1
  done
  for pid in "${PIDS[@]}"; do
    kill -KILL -- "-$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  if [[ "${status}" -ne 0 ]]; then
    echo "E2E check failed; logs are in ${LOG_DIR}" >&2
    for log in roscore.log gzserver.log px4.log mavros.log; do
      if [[ -f "${LOG_DIR}/${log}" ]]; then
        echo "---- ${log} ----" >&2
        tail -n 120 "${LOG_DIR}/${log}" >&2 || true
      fi
    done
  else
    rm -rf -- "$LOG_DIR" "$RUN_DIR"
  fi
  exit "${status}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

export PX4_SIM_MODEL="gazebo-classic_${MODEL}"
export PX4_SIM_HOSTNAME=localhost
export GAZEBO_PLUGIN_PATH="${PLUGIN_DIR}:${GAZEBO_PLUGIN_PATH:-}"
export GAZEBO_MODEL_PATH="${GAZEBO_ROOT}/models:${GAZEBO_MODEL_PATH:-}"
export LD_LIBRARY_PATH="${PLUGIN_DIR}:${LD_LIBRARY_PATH:-}"

setsid roscore >"${LOG_DIR}/roscore.log" 2>&1 &
PIDS+=("$!")

deadline=$((SECONDS + TIMEOUT_S))
until timeout 10 rosnode list >/dev/null 2>&1; do
  if (( SECONDS >= deadline )); then
    echo "timed out waiting for roscore" >&2
    exit 1
  fi
  sleep 1
done

setsid gzserver --verbose "${GAZEBO_ROOT}/worlds/empty.world" >"${LOG_DIR}/gzserver.log" 2>&1 &
PIDS+=("$!")

deadline=$((SECONDS + TIMEOUT_S))
until timeout 10 gz model --list >/dev/null 2>&1; do
  if (( SECONDS >= deadline )); then
    echo "timed out waiting for gzserver" >&2
    exit 1
  fi
  sleep 1
done

setsid "${REPO_ROOT}/scripts/run_px4_sitl.sh" \
  --runtime-root "${RUNTIME_ROOT}" \
  --work-dir "$RUN_DIR" \
  --instance 0 \
  -- -d >"${LOG_DIR}/px4.log" 2>&1 &
PIDS+=("$!")

deadline=$((SECONDS + TIMEOUT_S))
until grep -Eqi "Waiting for simulator to (connect|accept connection)" "${LOG_DIR}/px4.log"; do
  if grep -Eqi "Unknown model|Startup script returned with return value" "${LOG_DIR}/px4.log"; then
    echo "PX4 failed before Gazebo connection" >&2
    exit 1
  fi
  if (( SECONDS >= deadline )); then
    echo "timed out waiting for PX4 simulator startup" >&2
    exit 1
  fi
  sleep 1
done

deadline=$((SECONDS + TIMEOUT_S))
until timeout 10 gz model --spawn-file="${GAZEBO_ROOT}/models/${MODEL}/${MODEL}.sdf" --model-name="${MODEL}" -z 0.83 >/dev/null 2>&1; do
  if (( SECONDS >= deadline )); then
    echo "timed out spawning ${MODEL}" >&2
    exit 1
  fi
  sleep 1
done

deadline=$((SECONDS + TIMEOUT_S))
until grep -q "Startup script returned successfully" "${LOG_DIR}/px4.log"; do
  if grep -Eq "Startup script returned with return value|Error:" "${LOG_DIR}/px4.log"; then
    echo "PX4 startup failed" >&2
    exit 1
  fi
  if (( SECONDS >= deadline )); then
    echo "timed out waiting for PX4 startup success" >&2
    exit 1
  fi
  sleep 1
done

setsid roslaunch mavros px4.launch fcu_url:=udp://:14540@localhost:14580 gcs_url:= >"${LOG_DIR}/mavros.log" 2>&1 &
PIDS+=("$!")

deadline=$((SECONDS + TIMEOUT_S))
until timeout 10 rostopic echo -n1 /mavros/state 2>/dev/null | grep -q "connected: True"; do
  if (( SECONDS >= deadline )); then
    echo "timed out waiting for MAVROS FCU connection" >&2
    exit 1
  fi
  sleep 1
done

echo "Gazebo Classic + PX4 SITL + MAVROS E2E check passed"
