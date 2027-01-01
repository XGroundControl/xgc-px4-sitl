#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
# Retrieve only the three pinned public repositories. The build reads them offline.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/../lib/manifest.sh"
[[ -z "${PX4_RUNTIME_MANIFEST:-}" ]]
export GIT_NO_REPLACE_OBJECTS=1 GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_TERMINAL_PROMPT=0 GIT_NO_LAZY_FETCH=1
source_ids=(gazebo flow klt)
repositories=(PX4/PX4-SITL_gazebo-classic PX4/OpticalFlow ethz-ait/klt_feature_tracker)
commits=("$(require_manifest_value gazebo_commit)" "$(require_manifest_value optical_flow_commit)"
         "$(require_manifest_value klt_feature_tracker_commit)")
locations=(. external/OpticalFlow external/klt_feature_tracker)
mode="${1:-}"
folder="${2:-}"
[[ "$folder" == /* && "$folder" != / && ! -L "$folder" ]]
case "$mode" in
  fetch)
    [[ $# == 2 && ! -e "$folder" ]]
    mkdir "$folder"
    export GIT_ALLOW_PROTOCOL=https
    ;;
  extract)
    [[ $# == 3 && -d "$folder" && "$3" == /* && ! -e "$3" && ! -L "$3" ]]
    export GIT_ALLOW_PROTOCOL=''
    ;;
  *) exit 2 ;;
esac
git_read() {
  local repo="$1"
  shift
  git -c safe.directory="$repo" --git-dir="$repo" "$@"
}
for i in 0 1 2; do
  repo="$folder/${source_ids[i]}.git"
  sha="${commits[i]}"
  url="https://github.com/${repositories[i]}.git"
  [[ "$sha" =~ ^[a-f0-9]{40}$ ]]
  if [[ "$mode" == fetch ]]; then
    git init -q --template= --bare "$repo"
    git_read "$repo" -c http.followRedirects=false -c credential.helper= -c fetch.fsckObjects=true \
      fetch --no-tags --depth=1 --no-recurse-submodules "$url" "$sha"
  fi
  [[ -d "$repo" && ! -L "$repo" && ! -e "$repo/objects/info/alternates" ]]
  [[ "$(git_read "$repo" rev-parse --verify 'FETCH_HEAD^{commit}')" == "$sha" ]]
  if ((i > 0)); then
    sub="${locations[i]}"
    [[ "$(git_read "$previous" ls-tree "$parent" -- "$sub")" == "160000 commit $sha"$'\t'"$sub" ]]
    [[ "$(git_read "$previous" config --blob "$parent:.gitmodules" "submodule.$sub.url")" == "$url" ]]
  fi
  if [[ "$mode" == extract ]]; then
    if ((i == 0)); then
      dest="$3"
      mkdir -- "$dest"
    else
      dest="$dest/$sub"
      [[ "$(realpath -m -- "$dest")" == "$dest" ]]
      if [[ -d "$dest" ]]; then
        rmdir -- "$dest"
      fi
      mkdir -- "$dest"
    fi
    git_read "$repo" archive "$sha" | tar -x --no-same-owner -C "$dest"
  fi
  previous="$repo"
  parent="$sha"
done
