#!/usr/bin/env bash

require_sitl_notices() {
  local repo="$1" px4_commit="$2" gazebo_commit="$3" doc
  for doc in "$repo/manifest/copyright/px4.txt" \
    "$repo/manifest/copyright/gazebo.txt" "$repo/manifest/copyright/gazebo-assets.txt" \
    "$repo/manifest/optical-flow-notices.txt"; do
    if [[ ! -f "$doc" || -L "$doc" ]] || ! LC_ALL=C grep -q '[^[:space:]]' "$doc"; then
      echo "missing or empty reviewed SITL notice: $doc" >&2
      return 1
    fi
    if LC_ALL=C grep -aFq 'LicenseRef-XGC-NonCommercial' "$doc"; then
      echo "XGC non-commercial terms do not belong in the PX4 SITL notices: $doc" >&2
      return 1
    fi
  done
  if [[ ! "$px4_commit" =~ ^[0-9a-f]{40}$ ]] ||
    ! grep -Fxq "PX4-Commit: $px4_commit" "$repo/manifest/copyright/px4.txt" ||
    ! grep -Fxq "PX4-Commit: $px4_commit" "$repo/manifest/copyright/gazebo.txt"; then
    echo "reviewed SITL notices do not match the locked PX4 commit" >&2
    return 1
  fi
  if [[ ! "$gazebo_commit" =~ ^[0-9a-f]{40}$ ]] ||
    ! grep -Fxq "Gazebo-Commit: $gazebo_commit" "$repo/manifest/copyright/gazebo.txt" ||
    ! grep -Fxq "Gazebo-Commit: $gazebo_commit" "$repo/manifest/copyright/gazebo-assets.txt"; then
    echo "reviewed Gazebo notices do not match the locked Gazebo commit" >&2
    return 1
  fi
  (cd "$repo" && sha256sum --strict --check --status manifest/copyright/SHA256SUMS) || {
    echo "reviewed notice checksum mismatch" >&2
    return 1
  }
}

write_gazebo_copyright() {
  cat "$1/manifest/copyright/gazebo.txt" &&
    printf '\n\n===== Supplementary Gazebo asset notices =====\n\n' &&
    cat "$1/manifest/copyright/gazebo-assets.txt" &&
    printf '\n\n===== OpticalFlow and klt_feature_tracker =====\n\n' &&
    cat "$1/manifest/optical-flow-notices.txt"
}

check_installed_sitl_notices() {
  local repo="$1" root="${2%/}" runtime_pkg="$3" gazebo_pkg="$4"
  cmp "$repo/manifest/copyright/px4.txt" "$root/usr/share/doc/$runtime_pkg/copyright" &&
    write_gazebo_copyright "$repo" | cmp - "$root/usr/share/doc/$gazebo_pkg/copyright"
}
