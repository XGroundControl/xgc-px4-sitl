#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=.xgc2/scripts/lib/manifest.sh
source "${SCRIPT_DIR}/lib/manifest.sh"
source "${SCRIPT_DIR}/lib/copyright.sh"

REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
DOCKER_IMAGE="$(require_manifest_value docker_image)"
WORK_DIR="${PX4_DOCKER_WORK_DIR:-${REPO_ROOT}/.work/docker}"
OUTPUT_DIR="${PX4_DOCKER_OUTPUT_DIR:-${REPO_ROOT}/debs}"
DISTRIBUTION=focal
ARCHITECTURE="$(dpkg --print-architecture)"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --distribution) DISTRIBUTION="$2"; shift 2 ;;
    --architecture) ARCHITECTURE="$2"; shift 2 ;;
    --work-dir) WORK_DIR="$2"; shift 2 ;;
    --output-dir) OUTPUT_DIR="$2"; shift 2 ;;
    *) echo "Unexpected argument: $1" >&2; exit 2 ;;
  esac
done
case "$DISTRIBUTION:$ARCHITECTURE" in
  focal:amd64|focal:arm64|noble:amd64) ;;
  *) echo "Unsupported native target" >&2; exit 2 ;;
esac
[[ "$(dpkg --print-architecture)" == "$ARCHITECTURE" ]] || { echo "Wrong runner architecture" >&2; exit 2; }
[[ -z "${PX4_RUNTIME_MANIFEST:-}" ]] || { echo "Use the checked-in manifest" >&2; exit 2; }
case "${XGC2_APT_OVERLAY_URL:-}" in
  ""|https://apt.xgroundcontrol.com|https://apt.xgroundcontrol.com/) ;;
  *) echo "Expected the signed public APT repository" >&2; exit 2 ;;
esac
require_sitl_notices "${REPO_ROOT}" "$(require_manifest_value px4_commit)" "$(require_manifest_value gazebo_commit)"
mkdir -p "${WORK_DIR}" "${OUTPUT_DIR}"
[[ ! -L "$WORK_DIR" && ! -L "$OUTPUT_DIR" ]] || { echo "Use real build directories" >&2; exit 1; }
existing_work="$(find "$WORK_DIR" -mindepth 1 -print -quit)"
existing_deb="$(find "$OUTPUT_DIR" -name "*.deb" -print -quit)"
[[ -z "$existing_work" ]] || { echo "Use an empty build directory" >&2; exit 1; }
[[ -z "$existing_deb" ]] || { echo "Remove existing packages from the output directory" >&2; exit 1; }

WORK_DIR="$(realpath -- "$WORK_DIR")"
OUTPUT_DIR="$(realpath -- "$OUTPUT_DIR")"
if [[ "$DISTRIBUTION" == noble ]]; then
  exec "$SCRIPT_DIR/install_published_inputs.sh" "$WORK_DIR" "$OUTPUT_DIR"
fi

docker pull "$DOCKER_IMAGE"
docker run --rm --pull=never \
  -e ARCHITECTURE="$ARCHITECTURE" \
  -e DEBIAN_FRONTEND=noninteractive \
  -v "${REPO_ROOT}:/workspace/px4_sitl:ro" \
  -v "${WORK_DIR}:/workspace/work" \
  -v "${OUTPUT_DIR}:/workspace/out" \
  "${DOCKER_IMAGE}" \
  bash -lc '
    set -euo pipefail

    . /etc/os-release
    [[ "$VERSION_CODENAME" == focal && "$(dpkg --print-architecture)" == "$ARCHITECTURE" ]]
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y --no-install-recommends \
      bc \
      ca-certificates \
      ccache \
      cmake \
      curl \
      dpkg-dev \
      file \
      g++ \
      gazebo11 \
      gcc \
      genromfs \
      git \
      gstreamer1.0-plugins-bad \
      gstreamer1.0-plugins-good \
      gstreamer1.0-plugins-ugly \
      libeigen3-dev \
      libgazebo11-dev \
      libgstreamer-plugins-base1.0-dev \
      libgstreamer1.0-dev \
      libopencv-dev \
      libprotobuf-dev \
      libssl-dev \
      libxml2-dev \
      libxml2-utils \
      make \
      ninja-build \
      pkg-config \
      protobuf-compiler \
      python3 \
      python3-dev \
      python3-empy \
      python3-future \
      python3-jinja2 \
      python3-jsonschema \
      python3-lxml \
      python3-numpy \
      python3-packaging \
      python3-setuptools \
      python3-toml \
      python3-yaml \
      rsync \
      ros-noetic-gazebo-ros \
      ros-noetic-genmsg \
      ros-noetic-mavlink \
      ros-noetic-mavros \
      ros-noetic-mavros-extras \
      ros-noetic-rospack \
      unzip \
      zip

    cd /workspace/px4_sitl
    # Use Focal and Noetic packages for SITL. No firmware or workstation setup.
    set +u
    source /opt/ros/noetic/setup.bash
    set -u
    pkg-config --exists gstreamer-1.0 gstreamer-base-1.0 gstreamer-app-1.0
    python3 -c "import em, genmsg.msgs, genmsg.template_tools, jinja2, numpy, packaging, toml, yaml
from lxml import etree
print(etree.LXML_VERSION)"
    # Focal lacks Kconfiglib. Import the reviewed pure Python wheel directly.
    kconfig="/tmp/kconfiglib-14.1.0-py2.py3-none-any.whl"
    curl --fail --silent --show-error --proto "=https" --retry 3 --max-time 120 \
      --output "$kconfig" "https://files.pythonhosted.org/packages/8a/f1/d98a89231e779b079b977590efcc31249d959c8f1d4b5858cad69695ff9c/kconfiglib-14.1.0-py2.py3-none-any.whl"
    echo "edcd35a20e7e138a9a9e96149027f805f785e818d2eae400b6fa8b0c8845114a  $kconfig" | sha256sum --check --strict -
    export PYTHONPATH="$kconfig${PYTHONPATH:+:$PYTHONPATH}"
    python3 -c "import defconfig, genconfig, kconfiglib, menuconfig, os, sys
from future import standard_library
from future.utils import iteritems
from jsonschema import validate
if kconfiglib.VERSION != (14, 1, 0) or not kconfiglib.__file__.startswith(sys.argv[1] + os.sep):
    raise SystemExit(1)" "$kconfig"

    test ! -e /workspace/work/PX4-Autopilot || { echo "Use an empty build directory" >&2; exit 1; }
    PX4_DIR="$(.xgc2/scripts/fetch_px4.sh --work-dir /workspace/work)"
    .xgc2/scripts/build_px4_runtime.sh --px4-dir "${PX4_DIR}"
    .xgc2/scripts/extract_px4_runtime.sh --px4-dir "${PX4_DIR}" --output-dir /workspace/work/runtime-stage
    .xgc2/scripts/extract_gazebo_classic_runtime.sh --px4-dir "${PX4_DIR}" --output-dir /workspace/work/gazebo-stage
    .xgc2/scripts/check_px4_runtime.sh /workspace/work/runtime-stage
    .xgc2/scripts/build_deb.sh \
      --runtime-dir /workspace/work/runtime-stage \
      --gazebo-dir /workspace/work/gazebo-stage \
      --output-dir /workspace/out

    (
      source .xgc2/scripts/lib/manifest.sh
      source .xgc2/scripts/lib/copyright.sh
      GAZEBO_DEB_PACKAGE="$(require_manifest_value package_name)"
      RUNTIME_DEB_PACKAGE="${GAZEBO_DEB_PACKAGE/-xgc-gazebo-sim-px4-/-xgc-px4-sitl-}"
      version="$(require_manifest_value debian_version)~focal"
      arch="$(dpkg --print-architecture)"
      runtime="/workspace/out/${RUNTIME_DEB_PACKAGE}_${version}_${arch}.deb"
      gazebo="/workspace/out/${GAZEBO_DEB_PACKAGE}_${version}_${arch}.deb"
      [[ -f "$runtime" && ! -L "$runtime" ]]
      [[ -f "$gazebo" && ! -L "$gazebo" ]]
      dpkg -i "$runtime" "$gazebo"
      apt-get check
      check_installed_sitl_notices "$PWD" / "${RUNTIME_DEB_PACKAGE}" "${GAZEBO_DEB_PACKAGE}"
      INSTALL_PREFIX="$(manifest_value install_prefix)"
      GAZEBO_RUNTIME_PREFIX="$(manifest_value gazebo_runtime_prefix)"
      RUNTIME_ROS_PACKAGE="$(manifest_value runtime_ros_package)"
      GAZEBO_ROS_PACKAGE="$(manifest_value gazebo_ros_package)"
      .xgc2/scripts/check_px4_runtime.sh "${INSTALL_PREFIX}"
      test -f "${GAZEBO_RUNTIME_PREFIX}/models/iris/iris.sdf"
      test -f "${GAZEBO_RUNTIME_PREFIX}/worlds/empty.world"
      set +u
      source /opt/ros/noetic/setup.bash
      set -u
      test "$(rospack find "${RUNTIME_ROS_PACKAGE}")" = "/opt/ros/noetic/share/${RUNTIME_ROS_PACKAGE}"
      test "$(rospack find "${GAZEBO_ROS_PACKAGE}")" = "/opt/ros/noetic/share/${GAZEBO_ROS_PACKAGE}"
      roslaunch --files "${GAZEBO_ROS_PACKAGE}" iris.launch >/tmp/px4-sitl-runtime-launch-files.txt
      for model in iris standard_vtol; do
        python3 -IB .xgc2/scripts/model_scope.py --prefix /opt/ros/noetic --suite focal --model "$model"
      done
    )
  '

echo "Debian package output:"
find "${OUTPUT_DIR}" -maxdepth 1 -type f -name "*.deb" -print | sort
