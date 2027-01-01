#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# Build from the signed SDK and check the result against a separate provider.
set -euo pipefail
[[ $# == 2 && "$(dpkg --print-architecture)" == amd64 ]]
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
export DISTRIBUTION=noble
WORK_DIR="$1"
OUTPUT_DIR="$2"
for location in "$WORK_DIR" "$OUTPUT_DIR" "$REPO_ROOT"; do
  [[ "$location" == /* && "$location" != *,* && -d "$location" && ! -L "$location" ]]
done
[[ "$WORK_DIR" != "$OUTPUT_DIR" && -z "$(find "$WORK_DIR" -mindepth 1 -print -quit)" ]]
[[ -z "$(find "$OUTPUT_DIR" -name '*.deb' -print -quit)" ]]
DOCKER_IMAGE="$(python3 -IB "$SCRIPT_DIR/noble/builder.py")"
python3 -IB "$SCRIPT_DIR/noble/verified_runtime_probe.py"
docker pull "$DOCKER_IMAGE"
# Only this phase reads the signed SDK repository. It sees no project sources.
SDK_MOUNTS=()
SDK_VOLUME=
if [[ "$DISTRIBUTION" == noble ]]; then
  for origin in "${XGC2_APT_SOURCE_URL:-}" "${XGC2_APT_BASE_URL:-}" "${XGC2_APT_OVERLAY_URL:-}"; do
    case "$origin" in
      ''|https://apt.xgroundcontrol.com|https://apt.xgroundcontrol.com/) ;;
      *) echo "Expected the signed public SDK repository." >&2; exit 2 ;;
    esac
  done
  reader="$SCRIPT_DIR/product-apt.sh"
  [[ -x "$reader" && ! -L "$reader" ]]
  SDK_VOLUME="$(docker volume create)"
  [[ "$SDK_VOLUME" =~ ^[0-9a-f]{64}$ ]]
  cleanup_sdk() {
    local status=$?
    docker volume rm "$SDK_VOLUME" >/dev/null || status=1
    exit "$status"
  }
  trap cleanup_sdk EXIT
  docker run --rm --pull=never -i \
    -e DEBIAN_FRONTEND=noninteractive \
    --mount "type=bind,source=$reader,destination=/helper.sh,readonly" \
    --mount "type=volume,source=$SDK_VOLUME,destination=/cache" \
    "$DOCKER_IMAGE" bash -s <<'FETCH_SDK'
set -euo pipefail
. /etc/os-release
[[ "$VERSION_CODENAME" == noble && ! -e /opt/ros ]]
arch="$(dpkg --print-architecture)"
case "$arch" in
  amd64) digest=1b71ca1952066926f90c06360b4960948056a7789f1f31b64e83a3262e08eacb ;;
  arm64) digest=f7c4bd2b47e6f32843c3225e6806b0408b7b21e478b8d1f14313934aa550ab34 ;;
  *) echo "Unsupported SDK architecture" >&2; exit 2 ;;
esac
bash /helper.sh noble main "$arch"
apt-get -o APT::Update::Error-Mode=any update
apt-get -o Dir::Cache::archives=/cache --download-only --no-remove --no-install-recommends install -y xgc-ros-noetic=1.0.1-3~noble
cd /cache
printf '%s  %s\n' "$digest" "xgc-ros-noetic_1.0.1-3~noble_${arch}.deb" | sha256sum --check --strict -
sha256sum -- *.deb >SHA256SUMS
FETCH_SDK
  SDK_MOUNTS=(--mount "type=volume,source=$SDK_VOLUME,destination=/cache,readonly")
fi

[[ "$DISTRIBUTION" == noble && "$SDK_VOLUME" =~ ^[0-9a-f]{64}$ ]]
inputs="$WORK_DIR/inputs"
packages="$WORK_DIR/packages"
mkdir -- "$inputs" "$packages"
python3 -IB "$SCRIPT_DIR/noble/verified_focal_inputs.py" --destination "$inputs/focal"
"$SCRIPT_DIR/noble/sources.sh" fetch "$inputs/sources"
# Only a fresh verification container can see the runtime probe.
python3 -IB "$SCRIPT_DIR/noble/verified_runtime_probe.py" --destination "$WORK_DIR/probe"

docker run --rm --pull=never --network none -i \
  -e DISTRIBUTION -e DEBIAN_FRONTEND=noninteractive \
  "${SDK_MOUNTS[@]}" \
  --mount "type=bind,source=$SCRIPT_DIR,destination=/project/.xgc2/scripts,readonly" \
  --mount "type=bind,source=$REPO_ROOT/manifest,destination=/project/manifest,readonly" \
  --mount "type=bind,source=$inputs,destination=/inputs,readonly" \
  --mount "type=bind,source=$packages,destination=/packages" \
  "$DOCKER_IMAGE" bash -s <<'BUILD_NOBLE'
set -euo pipefail
cd /project
[[ "$DISTRIBUTION" == noble && "$(dpkg --print-architecture)" == amd64 ]]
# The rest of the build, including package installation and tests, is offline.
if [[ "$DISTRIBUTION" == noble ]]; then
  [[ ! -e /opt/ros ]]
  (cd /cache && sha256sum --check --strict --quiet SHA256SUMS)
  apt-get --no-remove --no-install-recommends install -y /cache/*.deb
  [[ "$(dpkg-query -W -f='${db:Status-Status} ${Version} ${Architecture}' xgc-ros-noetic)" == "installed 1.0.1-3~noble $(dpkg --print-architecture)" ]]
  [[ -s /opt/ros/noetic/setup.bash ]]
fi

.xgc2/scripts/noble/build-noble-px4-sitl-114.sh --out-dir /packages
BUILD_NOBLE

docker run --rm --pull=never --network none -i \
  -e DISTRIBUTION -e DEBIAN_FRONTEND=noninteractive \
  "${SDK_MOUNTS[@]}" \
  --mount "type=bind,source=$SCRIPT_DIR,destination=/project/.xgc2/scripts,readonly" \
  --mount "type=bind,source=$REPO_ROOT/manifest,destination=/project/manifest,readonly" \
  --mount "type=bind,source=$WORK_DIR/probe,destination=/probe,readonly" \
  --mount "type=bind,source=$packages,destination=/packages,readonly" \
  "$DOCKER_IMAGE" bash -s <<'VERIFY_NOBLE'
set -euo pipefail
cd /project
[[ "$DISTRIBUTION" == noble && "$(dpkg --print-architecture)" == amd64 ]]
# The rest of the build, including package installation and tests, is offline.
if [[ "$DISTRIBUTION" == noble ]]; then
  [[ ! -e /opt/ros ]]
  (cd /cache && sha256sum --check --strict --quiet SHA256SUMS)
  apt-get --no-remove --no-install-recommends install -y /cache/*.deb
  [[ "$(dpkg-query -W -f='${db:Status-Status} ${Version} ${Architecture}' xgc-ros-noetic)" == "installed 1.0.1-3~noble $(dpkg --print-architecture)" ]]
  [[ -s /opt/ros/noetic/setup.bash ]]
fi

.xgc2/scripts/noble/verify_noble_runtime.sh
VERIFY_NOBLE

shopt -s nullglob
debs=("$packages"/*.deb)
[[ "${#debs[@]}" == 2 ]]
for deb in "${debs[@]}"; do
  [[ -f "$deb" && ! -L "$deb" ]]
  ( set -C; cat "$deb" > "$OUTPUT_DIR/${deb##*/}" )
done
