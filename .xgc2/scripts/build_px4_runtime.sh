#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=.xgc2/scripts/lib/manifest.sh
source "${SCRIPT_DIR}/lib/manifest.sh"

PX4_DIR="${PX4_DIR:-}"
BUILD_TARGET="$(require_manifest_value build_target)"
PX4_CMAKE_BUILD_TYPE="${PX4_CMAKE_BUILD_TYPE:-$(manifest_value px4_cmake_build_type)}"
OPTIMIZATION_LEVEL="${OPTIMIZATION_LEVEL:-$(manifest_value optimization_level)}"
GAZEBO_BUILD_TARGET="$(manifest_value gazebo_build_target)"
PX4_CMAKE_BUILD_TYPE="${PX4_CMAKE_BUILD_TYPE:-RelWithDebInfo}"
OPTIMIZATION_LEVEL="${OPTIMIZATION_LEVEL:-O3}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --px4-dir)
      PX4_DIR="$2"
      shift 2
      ;;
    --target)
      BUILD_TARGET="$2"
      shift 2
      ;;
    --gazebo-target)
      GAZEBO_BUILD_TARGET="$2"
      shift 2
      ;;
    *)
      echo "unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -z "${PX4_DIR}" || ! -d "${PX4_DIR}" ]]; then
  echo "--px4-dir is required and must point to a PX4-Autopilot checkout" >&2
  exit 1
fi

# Verify the original DDS inputs and resolve its tag inside a disposable mirror.
dds_path=src/modules/uxrce_dds_client/Micro-XRCE-DDS-Client
dds_commit=4248559f3b111155c783e524e461ccc83e768103
test "$(git -C "$PX4_DIR" rev-parse HEAD)" = "$(require_manifest_value px4_commit)"
test "$(git -C "$PX4_DIR" ls-tree HEAD -- "$dds_path")" = "160000 commit $dds_commit"$'\t'"$dds_path"
test "$(git -C "$PX4_DIR/$dds_path" rev-parse HEAD)" = "$dds_commit"
python3 -I - "$PX4_DIR" "$dds_path" <<'PY_CDR'
from hashlib import sha256
from pathlib import Path
import sys

dds = Path(sys.argv[1]).resolve() / sys.argv[2]
for name, digest in {
    "CMakeLists.txt": "5d4b2d45bfe21feba04aef99e9c434e2c5118393820a240c603fe6d484ba96a9",
    "cmake/SuperBuild.cmake": "20de0bc7a1a2da47c843b14809cb2b706bd19425b0d180925d0f56722dff88af",
}.items():
    path = dds / name
    if path.resolve() != path or sha256(path.read_bytes()).hexdigest() != digest:
        raise SystemExit("Unreviewed DDS input: " + name)
PY_CDR

cdr_url=https://github.com/eProsima/Micro-CDR.git
cdr_pin="$(require_manifest_value micro_cdr_commit)"
[[ "$cdr_pin" = 1c712a08cf5571af0435bf1d881075e813c09513 ]] || exit 1
scratch="$(realpath -- "${TMPDIR:-/tmp}")"
case "$scratch/" in
  "$(realpath -- "$PX4_DIR")/"*) echo "Keep TMPDIR outside the source tree" >&2; exit 1 ;;
esac
cdr_root="$(mktemp -d "$scratch/px4-cdr.XXXXXXXX")"
trap 'rm -rf -- "$cdr_root"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
mirror="$cdr_root/micro-cdr.git"
export GIT_NO_REPLACE_OBJECTS=1 GIT_TERMINAL_PROMPT=0
git -c http.followRedirects=false clone --bare --no-local --single-branch --branch v2.0.0 "$cdr_url" "$mirror"
test "$(git -C "$mirror" rev-parse --verify 'refs/tags/v2.0.0^{}')" = "$cdr_pin"
test "$(git -C "$mirror" rev-parse --verify HEAD)" = "$cdr_pin"
tag_object="$(git -C "$mirror" rev-parse --verify refs/tags/v2.0.0)"

export HOME="$cdr_root/home"
export XDG_CONFIG_HOME="$HOME/.config" GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
export GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
mkdir -p "$HOME"
local_url="file://$mirror"
git config --file "$GIT_CONFIG_GLOBAL" "url.$local_url.insteadOf" "$cdr_url"
test "$(git ls-remote --get-url "$cdr_url")" = "$local_url"
test "$(git ls-remote --exit-code --refs "$cdr_url" refs/tags/v2.0.0)" = "$tag_object"$'\trefs/tags/v2.0.0'
echo "Verified local Micro CDR mirror at $cdr_pin"

export PX4_CMAKE_BUILD_TYPE
export CFLAGS="${CFLAGS:-} -${OPTIMIZATION_LEVEL} -DNDEBUG"
export CXXFLAGS="${CXXFLAGS:-} -${OPTIMIZATION_LEVEL} -DNDEBUG"

echo "PX4 build type: ${PX4_CMAKE_BUILD_TYPE}"
echo "PX4 optimization level: -${OPTIMIZATION_LEVEL}"

make -C "${PX4_DIR}" "${BUILD_TARGET}"

if [[ -n "${GAZEBO_BUILD_TARGET}" ]]; then
  make -C "${PX4_DIR}" "${BUILD_TARGET}" "${GAZEBO_BUILD_TARGET}"
fi
