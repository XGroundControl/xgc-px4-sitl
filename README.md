# PX4 SITL 1.14.4

ROS Noetic runtime and Gazebo Classic models for Ubuntu 20.04 (`amd64`, `arm64`)
and Ubuntu 24.04 (`amd64`).

Install both packages with apt, then verify the package path and launch file:

~~~sh
sudo apt install ros-noetic-xgc-px4-sitl-1-14 ros-noetic-xgc-gazebo-sim-px4-1-14
rospack find gazebo_sim_px4_1_14
roslaunch --files gazebo_sim_px4_1_14 iris.launch
~~~

## Platform Support and Model Scope

- **Ubuntu 20.04 (Focal)**: native `amd64` and `arm64` packages built from the
  upstream commits pinned in `manifest/px4_runtime.yaml` with cleaned ELF
  loader paths and binary mesh headers.
- **Ubuntu 24.04 (Noble)**: native `amd64` packages built offline against the
  published `xgc-ros-noetic` SDK and verified signed Focal `1.14.4-26` runtime
  inputs, compiling the Noble Gazebo Classic 11 plugin subset for **Iris** and
  **Standard VTOL** (`manifest/model-scope.json`). Models requiring optional
  plugins outside that subset (such as `boat` or `plane`) are not supported on
  Ubuntu 24.04.

## Building Locally

Run `.xgc2/scripts/build_runtime_deb_in_docker.sh --distribution <focal|noble> --architecture <amd64|arm64>`
on a matching native host (`focal/amd64`, `focal/arm64`, or `noble/amd64`).
The build uses the pinned revisions in `manifest/px4_runtime.yaml` and writes
packages to `debs/`.

The packaged set omits R1 Rover, Matrice 100 and Matrice 100 Optical Flow.
See [NOTICE](NOTICE) and `manifest/copyright/` for component licenses and credits.
